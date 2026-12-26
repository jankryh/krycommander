import SwiftUI
import KryCommanderCore

/// What the sheet shows while the window mounts: the window sets these, the sheet only displays them.
@MainActor final class ConnectModel: ObservableObject {
    @Published var busy = false
    @Published var message: String?
    @Published var hosts: [String] = []     // `Host` aliases of ~/.ssh/config
}

/// Connect to Server (V13-AC-57). Validation is Core's `ServerURL.parse`; mounting, timeout and Cancel are the window's
/// `NetworkMounter`. The sheet never asks for a password: the system shows its own dialog when the server needs one.
struct ConnectServerSheet: View {
    @State private var text = ""
    @State private var save = false
    @ObservedObject var model: ConnectModel
    let recent: [ServerURL]
    let connect: (ServerURL, Bool) -> Void
    let cancel: () -> Void   // also stops a running attempt

    private var parsed: (server: ServerURL?, error: String?) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return (nil, nil) }
        do throws(CoreError) { return (try ServerURL.parse(text), nil) } catch { return (nil, message(for: error)) }
    }

    /// `sftp://` + the start of a `Host` alias (an optional `user@` is kept): the matching aliases, to click.
    private var suggestions: [String] {
        guard let r = text.range(of: "sftp://", options: [.anchored, .caseInsensitive]) else { return [] }
        let rest = String(text[r.upperBound...])
        let typed = rest.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).last.map(String.init) ?? ""
        guard !typed.contains("/"), !typed.contains(":") else { return [] }
        let t = typed.lowercased()
        return Array(model.hosts.filter { $0.lowercased().hasPrefix(t) && $0.lowercased() != t }.prefix(6))
    }

    private func complete(_ host: String) {
        guard let r = text.range(of: "sftp://", options: [.anchored, .caseInsensitive]) else { return }
        let rest = text[r.upperBound...]
        let user = rest.lastIndex(of: "@").map { String(rest[...$0]) } ?? ""
        text = "sftp://" + user + host
    }

    var body: some View {
        let p = parsed
        VStack(alignment: .leading, spacing: 10) {
            Text(L("connect.title")).font(.headline)
            TextField(L("connect.placeholder"), text: $text)
                .textFieldStyle(.roundedBorder).disabled(model.busy)
                .onSubmit { if let s = p.server, !model.busy { connect(s, save) } }
            if let e = p.error { Text(e).font(.caption).foregroundStyle(.red) }
            else if let m = model.message { Text(m).font(.caption).foregroundStyle(.orange) }
            if !suggestions.isEmpty {
                Text(L("connect.hosts")).font(.caption).foregroundStyle(.secondary)
                HStack { ForEach(suggestions, id: \.self) { h in Button(h) { complete(h) }.buttonStyle(.link) } }
            }
            if !recent.isEmpty {
                Text(L("connect.recent")).font(.caption).foregroundStyle(.secondary)
                List(recent, id: \.string) { s in
                    Text(s.string).font(.system(size: 12, design: .monospaced)).onTapGesture { text = s.string }
                }.frame(height: 110)
            }
            Toggle(L("connect.save"), isOn: $save).disabled(model.busy)
            HStack {
                if model.busy { ProgressView().controlSize(.small); Text(L("connect.connecting")).font(.caption) }
                Spacer()
                Button(L("review.cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L("connect.connect")) { if let s = p.server { connect(s, save) } }
                    .keyboardShortcut(.defaultAction).disabled(p.server == nil || model.busy)
            }
        }
        .padding(16).frame(width: 460)
    }
}
