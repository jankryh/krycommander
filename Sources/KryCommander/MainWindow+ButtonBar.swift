import AppKit
import KryCommanderCore

/// What a dropped or chosen path is. Reads the file system: call it off the main thread only.
nonisolated func barKind(of url: URL) -> OpenKind {
    let v = try? url.resourceValues(forKeys: [.isApplicationKey, .isDirectoryKey, .isPackageKey])
    if v?.isApplication == true { return .app }
    if v?.isDirectory == true, v?.isPackage != true { return .folder }
    return .file                // a package that is no app counts as a file
}

/// Button bar glue (ADR 0015). Core decides what a button is and what it hands over; this file only maps events.
extension MainWindowController {
    /// Called once from `init`: the bar sits under the title band, over the rail and both panes.
    func installButtonBar(in root: NSView) {
        root.addSubview(buttonBar)
        NSLayoutConstraint.activate([
            buttonBar.topAnchor.constraint(equalTo: root.topAnchor, constant: 28),
            buttonBar.leadingAnchor.constraint(equalTo: root.leadingAnchor), buttonBar.trailingAnchor.constraint(equalTo: root.trailingAnchor)])
        buttonBar.onRun = { [weak self] in self?.runBarItem($0) }
        buttonBar.onEdit = { [weak self] in self?.showToolbarSettings(select: $0.id) }
        buttonBar.onRemove = { [weak self] item in self?.applyButtonBar { $0.remove(id: item.id) } }
        buttonBar.onDrop = { [weak self] in self?.addDropped($0) }
        rebuildButtonBar()
    }

    func rebuildButtonBar() {
        buttonBar.setVisible(workspace.buttonBar.visible)
        buttonBar.rebuild(workspace.buttonBar, registry: CommandRegistry(user: workspace.userCommands))
    }

    /// Edits the bar, redraws it and saves the workspace.
    func applyButtonBar(_ edit: (inout ButtonBar) -> Void) { edit(&workspace.buttonBar); rebuildButtonBar(); persist() }

    @objc func toggleButtonBar() { applyButtonBar { $0.visible.toggle() } }

    /// A command goes through the palette path (same SFTP refusal, user-command runner and placeholders); an `open`
    /// button hands URLs to the system, never shell text.
    func runBarItem(_ item: ButtonBarItem) {
        switch item.action {
        case .command(let id): run(command: id, argument: "", via: .mouse)
        case .open(let path, let kind): openBarPath(path, kind)
        }
    }

    private func openBarPath(_ path: String, _ kind: OpenKind) {
        let url = URL(fileURLWithPath: path), pane = active
        let local = pane.remote == nil && pane.zip == nil
        let targets = ButtonBar.openURLs(kind, path: path, targets: pane.targetEntries.map(\.url), paneIsLocal: local)
        Task { @MainActor [weak self] in
            let there = await Task.detached { FileManager.default.fileExists(atPath: path) }.value      // off main: a dead volume must not freeze the UI
            guard let self else { return }
            guard there else { self.status.stringValue = L("error.notFound", path); return }
            switch kind {
            case .folder: pane.go(to: url)
            case .file: NSWorkspace.shared.open(targets.first ?? url)
            case .app:
                let cfg = NSWorkspace.OpenConfiguration()
                if targets.isEmpty { NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: nil) }
                else { NSWorkspace.shared.open(targets, withApplicationAt: url, configuration: cfg, completionHandler: nil) }
            }
        }
    }

    /// Dropped items become buttons at the end of the bar; the kind is read off the main thread.
    func addDropped(_ urls: [URL]) {
        Task { @MainActor [weak self] in
            let items = await Task.detached { urls.compactMap { u in ButtonBar.item(forDropped: u, kind: barKind(of: u)) } }.value
            guard let self, !items.isEmpty else { return }
            self.applyButtonBar { b in items.forEach { b.add($0) } }
        }
    }

    @objc func showToolbarSettings() { showToolbarSettings(select: nil) }
    func showToolbarSettings(select: UUID?) {
        showSheet { close in
            ToolbarSettingsView(bar: workspace.buttonBar, commands: CommandRegistry(user: workspace.userCommands).commands, select: select,
                                change: { [weak self] bar in self?.applyButtonBar { $0 = bar } }, close: close)
        }
    }
}
