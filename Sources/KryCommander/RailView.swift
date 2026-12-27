import SwiftUI
import KryCommanderCore

/// Side rail (Cmd+Option+S): Favorites (drag in, reorder, rename, remove, Ctrl+1...9) and Recent folders/files (KryCommander's own history).
struct RailView: View {
    let places: Places
    let recent: RecentActivity
    let collapsed: Set<RailSection>
    let open: (URL) -> Void
    let rename: (String, String) -> Void
    let remove: (String) -> Void
    let add: (URL, Int?) -> Void
    let move: (String, String?) -> Void
    let openInNewTab: (URL) -> Void
    let setExpanded: (RailSection, Bool) -> Void
    // Network and Volumes (V13-AC-59); the facts were read off the main thread.
    let network: NetworkState
    let volumes: [VolumeFacts]
    let discovered: [ServerURL]
    let openServer: (ServerURL) -> Void
    let removeServer: (String) -> Void
    let connectedServers: Set<String>           // `sftp://user@host:port` of the open SFTP connections
    let disconnectServer: (ServerURL) -> Void
    let eject: (URL) -> Void
    var addHere: () -> Void = {}                         // Favorites +: the active pane's folder
    var addServer: () -> Void = {}                       // Network +: the Connect to Server sheet
    var saveServer: (ServerURL) -> Void = { _ in }       // keep a found or mounted server in Network
    var renameServer: (String) -> Void = { _ in }
    @State private var renaming: String?
    @State private var selected: String?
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
    private func header(_ title: String, _ s: RailSection, add: (() -> Void)? = nil, addHelp: String = "") -> some View {
        let b = expanded(s)
        return HStack(spacing: 4) {
            Button { b.wrappedValue.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: b.wrappedValue ? "chevron.down" : "chevron.right").frame(width: 10)
                    Text(title); Spacer()
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title).accessibilityValue(b.wrappedValue ? "expanded" : "collapsed")
            if let add {
                Button(action: add) { Image(systemName: "plus") }.buttonStyle(.plain).help(addHelp).accessibilityLabel(addHelp)
            }
        }.foregroundStyle(.secondary)
    }
    private func savable(_ v: VolumeFacts) -> ServerURL? {
        guard let r = v.remoteURL, let s = try? ServerURL.parse(r.absoluteString), !network.saved.contains(where: { $0.server == s }) else { return nil }
        return s
    }

    private func volumeRow(_ v: VolumeFacts) -> some View {
        HStack {
            Image(systemName: v.isNetwork ? "network" : v.isEjectable ? "externaldrive" : "internaldrive")
            Text(v.name).lineLimit(1); Spacer()
            if v.canEject {
                Button { eject(v.url) } label: { Image(systemName: "eject.fill") }
                    .buttonStyle(.plain).help(L("rail.eject")).accessibilityLabel(L("rail.eject"))
            }
        }
        .contentShape(Rectangle()).onTapGesture { open(v.url) }
    }

    /// Finder-like symbol per favourite, so Favourites match Network and Volumes (which already carry icons).
    static func symbol(for url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path, p = url.standardizedFileURL.path
        switch p {
        case home: return "house"
        case home + "/Desktop": return "menubar.dock.rectangle"
        case home + "/Documents": return "doc"
        case home + "/Downloads": return "arrow.down.circle"
        case "/Applications": return "square.grid.2x2"
        default: return p.contains("com~apple~CloudDocs") ? "icloud" : "folder"
        }
    }

    var body: some View {
        List(selection: $selected) {
            Section { if expanded(.places).wrappedValue {
                let favs = VolumeList.places(places.items, hidingNetworkIn: volumes)
                if favs.isEmpty { Text(L("rail.dragHere")).foregroundStyle(.secondary).font(.system(size: 11)) }
                ForEach(Array(favs.enumerated()), id: \.element.id) { i, p in
                    HStack {
                        if renaming == p.id {
                            TextField("", text: $newName).onSubmit { rename(p.id, newName); renaming = nil }
                        } else {
                            Label { Text(Self.displayName(p)).lineLimit(1) } icon: { Image(systemName: Self.symbol(for: p.url)).frame(width: 16) }
                        }
                        Spacer()
                        if i < 9 { Text("\(i + 1)").font(.system(size: 9)).foregroundStyle(.tertiary).help("⌃\(i + 1)") }   // Ctrl+1...9
                    }
                    // The whole row is the hit target, not just the label (double-click renames).
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { if renaming != p.id { newName = p.name; renaming = p.id } }
                    .onTapGesture { if renaming != p.id { selected = p.id; open(p.url) } }
                    .tag(p.id)
                    .contextMenu {
                        Button(L("rail.openNewTab")) { openInNewTab(p.url) }
                        Button(L("ctx.showInFinder")) { NSWorkspace.shared.activateFileViewerSelecting([p.url]) }
                        Button(L("rail.rename")) { newName = p.name; renaming = p.id }
                        Button(L("rail.remove")) { remove(p.id) }
                    }
                }
                .onMove { from, to in
                    guard let f = from.first, favs.indices.contains(f) else { return }
                    move(favs[f].id, to < favs.count ? favs[to].id : nil)
                }
                // Folders from a pane or Finder, dropped at the indicated position (a file adds its parent folder).
                .onInsert(of: [.fileURL]) { to, providers in
                    let at = to < favs.count ? places.items.firstIndex { $0.id == favs[to].id } : nil
                    for p in providers {
                        _ = p.loadObject(ofClass: URL.self) { url, _ in
                            if let url { DispatchQueue.main.async { add(url, at) } }
                        }
                    }
                }
            } } header: { header(L("rail.places"), .places, add: addHere, addHelp: L("rail.addHere")) }
            Section { if expanded(.network).wrappedValue {
                ForEach(network.saved) { s in
                    HStack {
                        Image(systemName: VolumeList.mounted(s.server, in: volumes) != nil || connectedServers.contains(RemoteServer(s.server).base) ? "externaldrive.connected.to.line.below.fill" : "server.rack")
                        Text(s.name).lineLimit(1); Spacer()
                    }
                    .contentShape(Rectangle()).onTapGesture { openServer(s.server) }
                    .contextMenu {
                        if connectedServers.contains(RemoteServer(s.server).base) { Button(L("sftp.disconnect")) { disconnectServer(s.server) } }
                        Button(L("rail.rename")) { renameServer(s.id) }
                        Button(L("rail.remove")) { removeServer(s.id) }
                    }
                }
                ForEach(volumes.filter(\.isNetwork), id: \.url) { v in
                    volumeRow(v).contextMenu {
                        if let s = savable(v) { Button(L("rail.saveServer")) { saveServer(s) } }
                        Button(L("rail.eject")) { eject(v.url) }
                    }
                }
                // Found by Bonjour and not saved yet (V13-AC-61).
                ForEach(discovered.filter { d in !network.saved.contains { $0.server == d } }, id: \.string) { d in
                    HStack { Image(systemName: "wifi"); Text(d.display).lineLimit(1); Spacer() }
                        .foregroundStyle(.secondary).contentShape(Rectangle()).onTapGesture { openServer(d) }
                        .contextMenu { Button(L("rail.saveServer")) { saveServer(d) } }
                }
            } } header: { header(L("rail.network"), .network, add: addServer, addHelp: L("rail.addServer")) }
            Section { if expanded(.volumes).wrappedValue {
                ForEach(VolumeList.disks(volumes), id: \.url) { v in volumeRow(v) }
            } } header: { header(L("rail.volumes"), .volumes) }
            Section { if expanded(.recentFolders).wrappedValue {
                ForEach(recent.items(Array(recent.folders.prefix(15))), id: \.url) { r in
                    HStack {
                        Text(r.url.lastPathComponent.isEmpty ? "/" : r.url.lastPathComponent)
                            .foregroundStyle(r.missing ? .secondary : .primary).strikethrough(r.missing)
                        Spacer()
                    }
                    .contentShape(Rectangle()).onTapGesture { if !r.missing { open(r.url) } }
                }
            } } header: { header(L("rail.recentFolders"), .recentFolders) }
            Section { if expanded(.recentFiles).wrappedValue {
                ForEach(recent.items(Array(recent.files.prefix(15))), id: \.url) { r in
                    HStack {
                        Text(r.url.lastPathComponent)
                            .foregroundStyle(r.missing ? .secondary : .primary).strikethrough(r.missing)
                        Spacer()
                    }
                    .contentShape(Rectangle()).onTapGesture { if !r.missing { open(r.url.deletingLastPathComponent()) } }
                }
            } } header: { header(L("rail.recentFiles"), .recentFiles) }
        }
        .onDeleteCommand { if let s = selected, places.items.contains(where: { $0.id == s }) { remove(s) } }   // Delete with the rail focused
        .font(.system(size: 12, design: .monospaced)).listStyle(.sidebar)
        .appTint()   // selected row in the app accent (orange by default), not the system blue
        .scrollContentBackground(.hidden).background(Color(nsColor: Theme.headerBg))
    }
}
