import AppKit
import KryCommanderCore

/// Command line glue (ADR 0014): `CommandLineParser` decides, the existing user-command runner runs. No own spawn or quoting.
extension MainWindowController {
    /// Called once from `init`: puts the bar between the panes and the action bar.
    func installCommandLine(in root: NSView, above actions: NSView) {
        root.addSubview(commandBar)
        NSLayoutConstraint.activate([
            commandBar.leadingAnchor.constraint(equalTo: split.leadingAnchor), commandBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            commandBar.bottomAnchor.constraint(equalTo: actions.topAnchor)])
        commandBar.onSubmit = { [weak self] in self?.submitCommandLine($0) }
        commandBar.onEscape = { [weak self] in self?.active.focus() }
        commandBar.onEdit = { [weak self] in self?.workspace.commandHistory.resetNavigation() }
        commandBar.onHistory = { [weak self] up, text in
            guard let self else { return nil }
            return up ? workspace.commandHistory.older(draft: text) : workspace.commandHistory.newer()
        }
        commandBar.setVisible(workspace.commandLineVisible); updateCommandLinePrompt()
    }

    func updateCommandLinePrompt() { commandBar.setPrompt(folder: active.state.folder) }
    var commandLineFocused: Bool { commandBar.isEditing }

    @objc func focusCommandLine() {
        if !workspace.commandLineVisible { workspace.commandLineVisible = true; commandBar.setVisible(true); persist() }
        window?.makeFirstResponder(commandBar.field)
    }
    @objc func toggleCommandLine() {
        workspace.commandLineVisible.toggle()
        commandBar.setVisible(workspace.commandLineVisible); persist()
        if !workspace.commandLineVisible, commandLineFocused { active.focus() }
    }

    func submitCommandLine(_ text: String) {
        let action = CommandLineParser.parse(text)
        switch action {
        case .empty: active.focus(); return
        case .refuse(let r): status.stringValue = L(r.messageKey); return
        default: break
        }
        let pane = active
        guard pane.remote == nil, pane.zip == nil else { status.stringValue = L("error.commandLineNotLocal"); return }
        workspace.commandHistory.record(text); persist()
        commandBar.field.stringValue = ""
        switch action {
        case .back: pane.goBack()
        case .cd(let t): changeFolder(pane, CommandLineParser.resolve(t, folder: pane.state.folder, home: FileManager.default.homeDirectoryForCurrentUser))
        case .run(let cmdText):
            do {
                let ctx = try expandContext()
                let cmd = try UserCommand.expand(cmdText, context: ctx, unknown: .literal)
                let title = CommandLineParser.title(cmdText)
                ops.run(userCommand: UserCommand.argv(cmd), cwd: ctx.folder, title: title) { [weak self] r in
                    DispatchQueue.main.async { self?.showUserCommandOutput(title, r) }
                }
            } catch let e as CoreError { alert(message(for: e)) } catch { alert(error.localizedDescription) }
        case .empty, .refuse: break
        }
    }

    /// Same context as a user command (one expander); the remote/archive checks mirror `runUserCommand`.
    private func expandContext() throws(CoreError) -> ExpandContext {
        let pane = active
        return try ExpandContext.forPanes(cursor: pane.cursorTarget, targets: pane.targetEntries,
                                          hasMarks: pane.isTree ? pane.tree?.marks.isEmpty == false : !pane.state.selection.isEmpty,
                                          folder: pane.state.folder, activeIsArchive: pane.zip != nil, activeIsRemote: pane.remote != nil,
                                          otherFolder: other.state.folder, otherIsLocal: other.zip == nil && other.remote == nil)
    }

    /// The folder check stays off the main thread (a dead network volume would block the UI).
    private func changeFolder(_ pane: PaneViewController, _ url: URL) {
        Task { @MainActor [weak self] in
            let kind = await Task.detached { () -> Int in
                var d: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &d) else { return 0 }
                return d.boolValue ? 2 : 1
            }.value
            switch kind {
            case 2: pane.go(to: url)
            case 1: self?.status.stringValue = L("error.typeMismatch", url.path)
            default: self?.status.stringValue = L("error.notFound", url.path)
            }
        }
    }

    /// While the field has the keyboard, item-acting menu equivalents are text edits or nothing (⌘⌫ never trashes files).
    /// `KryApplication.veto` calls this before the action runs.
    func commandLineVeto(_ sel: Selector) -> Bool {
        guard commandLineFocused, Self.itemActing.contains(sel), let editor = window?.firstResponder as? NSTextView else { return false }
        switch sel {
        case #selector(MainWindowController.selectAll as (MainWindowController) -> () -> Void): editor.selectAll(nil)
        case #selector(MainWindowController.copyPB): editor.copy(nil)
        case #selector(MainWindowController.paste): editor.paste(nil)
        case #selector(MainWindowController.undoLast): editor.undoManager?.undo()
        case #selector(MainWindowController.trashTargets): editor.deleteToBeginningOfParagraph(nil)
        case #selector(MainWindowController.open), #selector(MainWindowController.openWith): editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        default: break
        }
        return true
    }

    /// Item-acting selectors that have a text meaning: forwarded to the field editor by `commandLineVeto`.
    static let commandLineForwarded: Set<Selector> = [
        #selector(MainWindowController.selectAll as (MainWindowController) -> () -> Void), #selector(MainWindowController.copyPB),
        #selector(MainWindowController.paste), #selector(MainWindowController.undoLast), #selector(MainWindowController.trashTargets),
    ]

    static let itemActing: Set<Selector> = [
        #selector(MainWindowController.trashTargets), #selector(MainWindowController.copyToOther), #selector(MainWindowController.moveToOther),
        #selector(MainWindowController.rename), #selector(MainWindowController.newFolder), #selector(MainWindowController.clone),
        #selector(MainWindowController.open), #selector(MainWindowController.openWith), #selector(MainWindowController.enterPackage),
        #selector(MainWindowController.quickLook as (MainWindowController) -> () -> Void), #selector(MainWindowController.copyPB),
        #selector(MainWindowController.paste), #selector(MainWindowController.pasteMove), #selector(MainWindowController.copyPath),
        #selector(MainWindowController.selectAll as (MainWindowController) -> () -> Void), #selector(MainWindowController.deselectAll),
        #selector(MainWindowController.undoLast), #selector(MainWindowController.multiRename),
    ]
}
