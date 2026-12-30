import AppKit
import SwiftUI
import KryCommanderCore

/// Drag handle on the rail's right edge: resize cursor, live width (clamped by Core's `RailLayout`).
final class RailResizeHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?, onEnd: (() -> Void)?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDragged(with e: NSEvent) { onDrag?(superview?.convert(e.locationInWindow, from: nil).x ?? 0) }
    override func mouseUp(with e: NSEvent) { onEnd?() }
}

extension MainWindowController {
    func refreshRail() {
        railView?.removeFromSuperview()
        let v = NSHostingView(rootView: RailView(
            places: workspace.places, recent: workspace.recent, collapsed: workspace.railCollapsed,
            open: { [weak self] url in self?.active.go(to: url); self?.active.focus() },
            rename: { [weak self] id, name in self?.workspace.places.rename(id, to: name); self?.refreshRail(); self?.persist() },
            remove: { [weak self] id in self?.workspace.places.remove(id); self?.refreshRail(); self?.persist() },
            add: { [weak self] url, index in self?.addFavorite(url, at: index) },
            move: { [weak self] id, target in self?.workspace.places.move(id, before: target); self?.refreshRail(); self?.persist() },
            openInNewTab: { [weak self] in self?.openFavoriteInNewTab($0) },
            setExpanded: { [weak self] section, open in   // no refresh: the List already shows the new state
                if open { self?.workspace.railCollapsed.remove(section) } else { self?.workspace.railCollapsed.insert(section) }
                self?.persist() },
            network: workspace.network, volumes: volumeFacts, discovered: discoveredServers,
            openServer: { [weak self] in self?.openServer($0) },
            removeServer: { [weak self] id in self?.workspace.network.remove(id); self?.refreshRail(); self?.persist() },
            connectedServers: Set(sftpSessions.keys.map(\.base)),
            disconnectServer: { [weak self] in self?.sftpDisconnect(RemoteServer($0)) },
            eject: { [weak self] in self?.eject($0) },
            addHere: { [weak self] in guard let self, self.active.remote == nil else { return }; self.addFavorite(self.active.state.folder) },
            addServer: { [weak self] in self?.connectToServer() },
            saveServer: { [weak self] s in self?.workspace.network.save(s); self?.refreshRail(); self?.persist() },
            renameServer: { [weak self] id in self?.renameServer(id) }))
        v.translatesAutoresizingMaskIntoConstraints = false
        v.sizingOptions = []   // do not let the List's ideal height override the box: it must scroll, not clip
        railBox.fill = Theme.headerBg; railBox.edges = [.right]; railBox.addSubview(v, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: railBox.topAnchor), v.bottomAnchor.constraint(equalTo: railBox.bottomAnchor),
                                     v.leadingAnchor.constraint(equalTo: railBox.leadingAnchor), v.trailingAnchor.constraint(equalTo: railBox.trailingAnchor, constant: -1)])
        railView = v
    }

    /// Menu, ⌥⌘S and the title-bar button all land here: one state, `workspace.railVisible`.
    @objc func toggleRail() {
        workspace.railVisible.toggle()
        applyRail(); persist()
    }
    func applyRail() {
        if workspace.railVisible { refreshRail() }
        railWidthConstraint?.constant = workspace.railVisible ? CGFloat(workspace.railWidth) : 0
        railHost.isHidden = !workspace.railVisible
    }

    /// Title-bar toggle button (next to the window buttons) and the resize handle. Called once at startup.
    func installRailControls() {
        let b = NSButton(image: NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: L("rail.toggle")) ?? NSImage(),
                         target: self, action: #selector(toggleRail))
        b.isBordered = false; b.toolTip = L("rail.toggle"); b.setAccessibilityLabel(L("rail.toggle")); b.refusesFirstResponder = true
        // In the content view's title band, not an NSTitlebarAccessoryViewController: AppKit's accessory frame assertion
        // fired on wake with two displays and killed the app. The window has a full-size content view, so this sits in the bar.
        b.translatesAutoresizingMaskIntoConstraints = false
        if let root = window?.contentView {
            root.addSubview(b); window?.titleVisibility = .hidden   // the title text would sit under the button (Window menu and Mission Control keep it)
            NSLayoutConstraint.activate([b.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 80),
                                         b.centerYAnchor.constraint(equalTo: root.topAnchor, constant: 14)])
        }

        let h = RailResizeHandle(); h.translatesAutoresizingMaskIntoConstraints = false
        railBox.addSubview(h)
        NSLayoutConstraint.activate([h.topAnchor.constraint(equalTo: railBox.topAnchor), h.bottomAnchor.constraint(equalTo: railBox.bottomAnchor),
                                     h.trailingAnchor.constraint(equalTo: railBox.trailingAnchor), h.widthAnchor.constraint(equalToConstant: 6)])
        h.onDrag = { [weak self] x in
            guard let self else { return }
            self.workspace.railWidth = RailLayout.clampWidth(Double(x))
            self.railWidthConstraint?.constant = CGFloat(self.workspace.railWidth)
        }
        h.onEnd = { [weak self] in self?.persist() }
    }
}

extension MainWindowController {
    func renameServer(_ id: String) {
        guard let s = workspace.network.saved.first(where: { $0.id == id }) else { return }
        let a = NSAlert(); a.messageText = L("rail.rename")
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24)); f.stringValue = s.name
        a.accessoryView = f; a.addButton(withTitle: L("review.confirm")); a.addButton(withTitle: L("review.cancel"))
        a.beginSheetModal(for: window!) { [weak self] r in
            guard r == .alertFirstButtonReturn, let self else { return }
            self.workspace.network.rename(id, to: f.stringValue); self.refreshRail(); self.persist()
        }
    }
}
