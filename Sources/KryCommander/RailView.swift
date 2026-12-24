import SwiftUI
import KryCommanderCore

/// Side rail (Cmd+Option+S): Places (rename/remove, Return navigates) and Recent folders/files (KryCommander's own history).
struct RailView: View {
    let places: Places
    let recent: RecentActivity
    let open: (URL) -> Void
    let rename: (String, String) -> Void
    let remove: (String) -> Void
    @State private var renaming: String?
    @State private var newName = ""

    /// Seeded places keep their stored name, but are shown the way Finder shows them (localized folder names).
    /// A name the user changed is shown as typed.
    static func displayName(_ p: Place) -> String {
        let seeded = p.name == "Home" || p.name == p.url.lastPathComponent
        guard seeded else { return p.name }
        return p.name == "Home" ? L("menu.home") : FileManager.default.displayName(atPath: p.url.path)
    }

    var body: some View {
        List {
            Section(L("rail.places")) {
                ForEach(places.items) { p in
                    Group {
                        if renaming == p.id {
                            TextField("", text: $newName).onSubmit { rename(p.id, newName); renaming = nil }
                        } else {
                            Text(Self.displayName(p)).onTapGesture(count: 2) { open(p.url) }.onTapGesture { open(p.url) }
                        }
                    }
                    .contextMenu {
                        Button(L("rail.rename")) { newName = p.name; renaming = p.id }
                        Button(L("rail.remove")) { remove(p.id) }
                    }
                }
            }
            Section(L("rail.recentFolders")) {
                ForEach(recent.items(Array(recent.folders.prefix(15))), id: \.url) { r in
                    Text(r.url.lastPathComponent.isEmpty ? "/" : r.url.lastPathComponent)
                        .foregroundStyle(r.missing ? .secondary : .primary).strikethrough(r.missing)
                        .onTapGesture { if !r.missing { open(r.url) } }
                }
            }
            Section(L("rail.recentFiles")) {
                ForEach(recent.items(Array(recent.files.prefix(15))), id: \.url) { r in
                    Text(r.url.lastPathComponent)
                        .foregroundStyle(r.missing ? .secondary : .primary).strikethrough(r.missing)
                        .onTapGesture { if !r.missing { open(r.url.deletingLastPathComponent()) } }
                }
            }
        }
        .font(.system(size: 12, design: .monospaced)).listStyle(.sidebar)
        .scrollContentBackground(.hidden).background(Color(nsColor: Theme.headerBg))
    }
}
