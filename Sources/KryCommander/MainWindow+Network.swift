import AppKit
import SwiftUI
import KryCommanderCore

// Network locations, phase 1 (V13 item 5). Decisions are in Core (ServerURL, NetworkState, MountAttempt, VolumeList);
// this file connects them to NetFS and the window. Nothing here touches /Volumes paths or reads volume values on the main thread.
extension MainWindowController {
    /// ⌘K and `/connect`.
    @objc func connectToServer() {
        guard connectModel == nil else { return }
        let model = ConnectModel(); connectModel = model
        showSheet { close in
            ConnectServerSheet(model: model, recent: workspace.network.recent,
                connect: { [weak self] s, save in self?.connect(s, save: save, close: close) },
                cancel: { [weak self] in self?.mounter.cancel(); self?.cancelSFTPConnect(); close(); self?.connectModel = nil })
        }
        Task.detached { let h = SSHConfigFile.hosts(); await MainActor.run { model.hosts = h } }    // ~/.ssh/config read off the main thread
    }

    /// Rail click on a saved server: open its volume when mounted, else connect (no sheet unless it fails).
    func openServer(_ s: ServerURL) {
        if !s.isMountable { openSFTP(s); return }                  // a saved sftp:// server opens a pane, never a NetFS mount
        if let v = VolumeList.mounted(s, in: volumeFacts) { active.go(to: v.url); active.focus(); return }
        connect(s, save: false, close: nil)
    }

    private func connect(_ s: ServerURL, save: Bool, close: (() -> Void)?) {
        if save { workspace.network.save(s) }
        workspace.network.visit(s); persist(); refreshRail()
        if !s.isMountable { openSFTP(s, close: close); return }
        guard !mounter.isBusy else { return }
        connectModel?.busy = true; connectModel?.message = nil; status.stringValue = L("connect.connecting")
        mounter.mount(s) { [weak self] result in
            guard let self else { return }
            switch result {
            case .mounted(let url):
                self.connectModel?.busy = false; close?(); self.connectModel = nil
                self.status.stringValue = ""; self.reloadVolumes()
                self.active.go(to: url); self.active.focus()
            case .failed(let key): self.connectFailed(L(key), s)
            case .timedOut: self.connectFailed(L("network.error.timeout"), s)
            case .cancelled: self.connectModel?.busy = false; self.status.stringValue = L("network.error.cancelled")
            case .late(let url): self.reloadVolumes(); self.offerLate(url)
            }
        }
    }

    private func connectFailed(_ text: String, _ s: ServerURL) {
        status.stringValue = ""
        if let m = connectModel { m.busy = false; m.message = text } else { alert(text) }
    }

    /// A mount that finished after a timeout or Cancel: never opened silently; the user decides.
    private func offerLate(_ url: URL) {
        let a = NSAlert(); a.messageText = L("network.late.title", url.lastPathComponent)
        a.addButton(withTitle: L("network.late.open")); a.addButton(withTitle: L("network.late.eject")); a.addButton(withTitle: L("review.cancel"))
        a.beginSheetModal(for: window!) { [weak self] r in
            if r == .alertFirstButtonReturn { self?.active.go(to: url); self?.active.focus() }
            else if r == .alertSecondButtonReturn { self?.eject(url) }
        }
    }

    func eject(_ url: URL) {
        VolumeEjector.eject(url) { [weak self] error in
            DispatchQueue.main.async {
                if let error { self?.alert(L("network.eject.failed", url.lastPathComponent, error.localizedDescription)) }
                self?.reloadVolumes()
            }
        }
    }

    // MARK: mounted volumes (read off the main thread)

    /// Reads every mounted volume on a background queue; a stalled share can only stall that queue.
    func reloadVolumes() {
        volumeQueue.async { [weak self] in
            let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsLocalKey, .volumeIsInternalKey, .volumeIsEjectableKey,
                                          .volumeIsRemovableKey, .volumeIsRootFileSystemKey, .volumeURLForRemountingKey]
            let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
            let facts: [VolumeFacts] = urls.compactMap { u in
                guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
                let net = !(v.volumeIsLocal ?? true)
                return VolumeFacts(name: v.volumeName ?? u.lastPathComponent, url: u, isNetwork: net, isInternal: v.volumeIsInternal ?? true,
                                   isEjectable: (v.volumeIsEjectable ?? false) || (v.volumeIsRemovable ?? false),
                                   isBoot: v.volumeIsRootFileSystem ?? false, remoteURL: net ? v.volumeURLForRemounting : nil)
            }
            DispatchQueue.main.async { self?.volumeFacts = facts; self?.refreshRail(); self?.left.updateChrome(); self?.right.updateChrome() }
        }
    }

    /// Re-read on every mount and unmount (system notifications), once at startup.
    func watchVolumes() {
        let c = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            volumeObservers.append(c.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadVolumes() }
            })
        }
        reloadVolumes()
    }
}

// MARK: drive popup (V13-AC-60)
extension MainWindowController {
    @objc func volumesLeft() { showVolumePopup(for: left, from: left.volumeButton) }
    @objc func volumesRight() { showVolumePopup(for: right, from: right.volumeButton) }

    /// Menu of the volumes read by `reloadVolumes` (never read here); choosing one navigates that pane.
    func showVolumePopup(for pane: PaneViewController, from anchor: NSView) {
        let menu = NSMenu()
        let sections = VolumeList.sections(volumeFacts)
        if sections.isEmpty { menu.addItem(withTitle: L("volumes.none"), action: nil, keyEquivalent: "") }
        for (i, s) in sections.enumerated() {
            if i > 0 { menu.addItem(.separator()) }
            for v in s.volumes {
                let item = NSMenuItem(title: v.name, action: #selector(volumeChosen(_:)), keyEquivalent: "")
                item.target = self; item.representedObject = [pane, v.url] as [AnyObject]
                item.image = NSImage(systemSymbolName: v.isNetwork ? "network" : v.isEjectable ? "externaldrive" : "internaldrive", accessibilityDescription: nil)
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height), in: anchor)
    }

    @objc private func volumeChosen(_ item: NSMenuItem) {
        guard let a = item.representedObject as? [AnyObject], let pane = a[0] as? PaneViewController, let url = a[1] as? URL else { return }
        activate(pane); pane.go(to: url); pane.focus()
    }
}

// MARK: Bonjour (V13-AC-61)
extension MainWindowController {
    func applyDiscovery() {
        bonjour.onChange = { [weak self] found in self?.discoveredServers = found; self?.refreshRail() }
        if workspace.network.discovery { bonjour.start() } else { bonjour.stop() }
    }
}
