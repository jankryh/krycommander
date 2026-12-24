import SwiftUI
import KryCommanderCore

/// Side rail (Cmd+Option+S): Places (rename/remove, Return navigates) and Recent folders/files (KryCommander's own history).
struct RailView: View {
    let places: Places
    let recent: RecentActivity
    let collapsed: Set<RailSection>
    let open: (URL) -> Void
    let rename: (String, String) -> Void
    let remove: (String) -> Void
    let setExpanded: (RailSection, Bool) -> Void
    @State private var renaming: String?
    @State private var newName = ""

    /// Seeded places keep their stored name, but are shown the way Finder shows them (localized folder names).
    /// A name the user changed is shown as typed.
    static func displayName(_ p: Place) -> String {
        let seeded = p.name == "Home" || p.name == p.url.lastPathComponent
        guard seeded else { return p.name }
        return p.name == "Home" ? L("menu.home") : FileManager.default.displayName(atPath: p.url.path)
    }

    @State private var closed: Set<RailSection>?
    private func expanded(_ s: RailSection) -> Binding<Bool> {
        Binding(get: { !(closed ?? collapsed).contains(s) },
                set: { open in
                    var c = closed ?? collapsed
                    if open { c.remove(s) } else { c.insert(s) }
                    closed = c; setExpanded(s, open) })
    }

    /// Always-visible chevron header (the stock sidebar disclosure only shows on hover); content is shown while expanded.
    private func header(_ title: String, _ s: RailSection) -> some View {
        let b = expanded(s)
        return Button { b.wrappedValue.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: b.wrappedValue ? "chevron.down" : "chevron.right").frame(width: 10)
                Text(title); Spacer()
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .accessibilityLabel(title).accessibilityValue(b.wrappedValue ? "expanded" : "collapsed")
    }

    var body: some View {
        List {
            Section { if expanded(.places).wrappedValue {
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
            } } header: { header(L("rail.places"), .places) }
            Section { if expanded(.recentFolders).wrappedValue {
                ForEach(recent.items(Array(recent.folders.prefix(15))), id: \.url) { r in
                    Text(r.url.lastPathComponent.isEmpty ? "/" : r.url.lastPathComponent)
                        .foregroundStyle(r.missing ? .secondary : .primary).strikethrough(r.missing)
                        .onTapGesture { if !r.missing { open(r.url) } }
                }
            } } header: { header(L("rail.recentFolders"), .recentFolders) }
            Section { if expanded(.recentFiles).wrappedValue {
                ForEach(recent.items(Array(recent.files.prefix(15))), id: \.url) { r in
                    Text(r.url.lastPathComponent)
                        .foregroundStyle(r.missing ? .secondary : .primary).strikethrough(r.missing)
                        .onTapGesture { if !r.missing { open(r.url.deletingLastPathComponent()) } }
                }
            } } header: { header(L("rail.recentFiles"), .recentFiles) }
        }
        .font(.system(size: 12, design: .monospaced)).listStyle(.sidebar)
        .scrollContentBackground(.hidden).background(Color(nsColor: Theme.headerBg))
    }
}
