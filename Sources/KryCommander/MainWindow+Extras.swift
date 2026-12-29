import AppKit
import KryCommanderCore

// MARK: M3 preview and editor, X launchers and usage (decisions in Core; this is glue)

extension MainWindowController {
    /// Cmd+Option+P: the preview takes the place of the inactive pane and follows the active cursor.
    @objc func togglePreview() { previewOn.toggle(); layoutPreview(); syncPreview() }

    func layoutPreview() {
        preview.removeFromSuperview()
        left.view.isHidden = false; right.view.isHidden = false
        guard previewOn else { return }
        let idle = other
        idle.view.isHidden = true
        split.insertArrangedSubview(preview, at: idle === left ? 0 : 1)
    }

    func syncPreview() {
        guard previewOn else { return }
        let e = active.remote == nil ? active.state.cursorEntry : nil      // a server file is never read for the preview
        preview.show(active.isTree ? nil : e.flatMap { $0.kind == .directory ? nil : $0.url })
    }

    /// Cmd+E: Core decides editability; refusal is a localized message.
    @objc func editFile() {
        guard let e = active.state.cursorEntry, !active.isTree, e.kind != .directory, active.zip == nil else { return }
        if let open = editors.first(where: { $0.url == e.url }) { open.showWindow(nil); return }
        do {
            let ed = EditorWindowController(try GuardedSave.load(e.url))
            ed.onClose = { [weak self] c in self?.editors.removeAll { $0 === c } }
            editors.append(ed); ed.showWindow(nil)
        } catch { alert(message(for: error)) }
    }
    /// Cmd+S routes to the front editor window; nothing to do otherwise.
    @objc func saveEditor() { (NSApp.keyWindow?.windowController as? EditorWindowController)?.save() }

    private func launch(_ r: String?) { if let r { alert(r) } }
    @objc func openVSCode() { launch(ExternalTools.openVSCode(active.state.folder)) }
    @objc func openTerminal() { launch(ExternalTools.openTerminal(active.state.folder)) }
    @objc func openClaude() { launch(ExternalTools.openTool(.claude, active.state.folder)) }
    @objc func openCodex() { launch(ExternalTools.openTool(.codex, active.state.folder)) }

    @objc func exportUsage() {
        if let u = usage.exportReport() { status.stringValue = L("usage.exported", u.path) } else { alert(L("error.io", "report.md")) }
    }

    /// Menu / key / button → usage event. Palette runs are logged in `run(command:)`.
    func logAction(_ sel: Selector, sender: Any?) {
        guard let id = Self.commandIDs[NSStringFromSelector(sel)] else { return }
        let via: CommandVia = sender is NSMenuItem ? (NSApp.currentEvent?.type == .keyDown ? .shortcut : .menu)
            : sender is NSButton ? .mouse : .shortcut
        usage.log(.command(id: id, via: via))
    }
    static let commandIDs: [String: String] = [
        "copyToOther": "copy", "moveToOther": "move", "rename": "rename", "newFolder": "newFolder", "clone": "clone",
        "trashTargets": "trash", "refresh": "refresh", "toggleHidden": "hidden", "newTab": "newTab", "closeTab": "closeTab", "reopenTab": "reopenTab",
        "goBack": "back", "goForward": "forward", "goToFolder": "goTo", "search": "search", "findInFiles": "findInFiles", "findDuplicates": "findDuplicates", "splitFile": "splitFile", "joinFiles": "joinFiles", "toggleGitColumn": "gitColumn", "compareFiles": "compareFiles", "undoLast": "undo",
        "showOperations": "operations", "showJobs": "jobs", "folderSizes": "sizes", "toggleButtonBar": "toggleButtonBar", "zoomIn": "zoomIn", "zoomOut": "zoomOut", "zoomReset": "zoomReset",
        "toggleRail": "toggleRail", "addPlace": "addPlace", "zipAction": "zip", "goHome": "home", "quickLook": "quickLook",
        "togglePreview": "togglePreview", "editFile": "edit", "openVSCode": "openVSCode", "openTerminal": "openTerminal",
        "openClaude": "openClaude", "openCodex": "openCodex", "palette": "palette",
        "viewBrief": "viewBrief", "viewFull": "viewFull", "viewTree": "viewTree", "viewThumbnails": "viewThumbnails",
    ]
}
