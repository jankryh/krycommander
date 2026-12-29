import AppKit
import KryCommanderCore

/// Runs a process in its own process group so cancel can end the whole tree (ADR 0012).
enum UserCommandProcess {
    private final class Box: @unchecked Sendable { let lock = NSLock(); var done = false }

    static let run: UserCommandRunner = { argv, cwd, sink in
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return 127 }
        var fa: posix_spawn_file_actions_t?; posix_spawn_file_actions_init(&fa)
        var attr: posix_spawnattr_t?; posix_spawnattr_init(&attr)
        defer { posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&attr) }
        posix_spawn_file_actions_adddup2(&fa, fds[1], 1); posix_spawn_file_actions_adddup2(&fa, fds[1], 2)
        posix_spawn_file_actions_addclose(&fa, fds[0]); posix_spawn_file_actions_addclose(&fa, fds[1])
        posix_spawn_file_actions_addchdir(&fa, cwd.path)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP)); posix_spawnattr_setpgroup(&attr, 0)
        let cargs = argv.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, argv[0], &fa, &attr, cargs, environ)
        close(fds[1])
        guard rc == 0 else { close(fds[0]); return 127 }
        let box = Box(), child = pid, readFD = fds[0]
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Int32, Never>) in
                DispatchQueue.global().async {
                    var buf = [UInt8](repeating: 0, count: 65536)
                    while true { let n = read(readFD, &buf, buf.count); if n <= 0 { break }; sink(Data(buf[0..<n])) }
                    close(readFD)
                    var st: Int32 = 0; waitpid(child, &st, 0)
                    box.lock.withLock { box.done = true }
                    c.resume(returning: (st & 0x7f) == 0 ? (st >> 8) & 0xff : 128 + (st & 0x7f))
                }
            }
        } onCancel: {
            killpg(child, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if !box.lock.withLock({ box.done }) { killpg(child, SIGKILL) } }
        }
    }
}

extension OperationsController {
    /// A user command is a queue job outside planner and journal (ADR 0012).
    func run(userCommand argv: [String], cwd: URL, title: String, report: @escaping @Sendable (UserCommandResult) -> Void) {
        queue.enqueueLater(.userCommand(argv, cwd: cwd, title: title, run: UserCommandProcess.run, report: report))
    }
}

extension MainWindowController {
    @objc func runUserCommandItem(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { runUserCommand(id: id) }
    }

    func runUserCommand(id: String) {
        guard let u = workspace.userCommands.first(where: { $0.commandID == id }) else { return }
        let pane = active
        do {
            let ctx = try ExpandContext.forPanes(cursor: pane.cursorTarget, targets: pane.targetEntries,
                                                 hasMarks: pane.isTree ? pane.tree?.marks.isEmpty == false : !pane.state.selection.isEmpty,
                                                 folder: pane.state.folder, activeIsArchive: pane.zip != nil,
                                                 otherFolder: other.state.folder, otherIsLocal: other.zip == nil)
            let cmd = try UserCommand.expand(u.template, context: ctx)
            if u.runInTerminal { try openInTerminal(cmd, cwd: ctx.folder); return }
            ops.run(userCommand: UserCommand.argv(cmd), cwd: ctx.folder, title: u.name) { [weak self] r in
                DispatchQueue.main.async { self?.showUserCommandOutput(u.name, r) }
            }
        } catch let e as CoreError { alert(message(for: e)) } catch { alert(error.localizedDescription) }
    }

    func showUserCommandOutput(_ title: String, _ r: UserCommandResult) {
        showSheet { close in UserCommandOutputView(title: title, result: r, close: close) }
    }

    private func openInTerminal(_ cmd: String, cwd: URL) throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("krycommander-user-\(UUID().uuidString).command")
        try UserCommand.terminalScript(cmd, cwd: cwd).write(to: f, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.path)
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { alert(L("launch.missing", "Terminal")); return }
        // Terminal has read the script once it is open; remove it a minute later (m1).
        NSWorkspace.shared.open([f], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { try? FileManager.default.removeItem(at: f) }
        }
    }

    /// Settings changed shortcuts or commands: store, rebuild the menu bar, save.
    func applyKeymap(shortcuts: [String: String]? = nil, commands: [UserCommand]? = nil) {
        if let c = commands {
            for gone in workspace.userCommands where !c.contains(where: { $0.id == gone.id }) { workspace.removeUserCommand(id: gone.id) }
            workspace.userCommands = c
        }
        if let s = shortcuts { workspace.shortcuts = s }
        (NSApp.delegate as? AppDelegate)?.rebuildMenu(); rebuildButtonBar()
        persist()
    }

    @objc func showShortcutsSettings() {
        showSheet { close in
            ShortcutsView(commands: workspace.userCommands, overrides: workspace.shortcuts,
                          save: { [weak self] in self?.applyKeymap(shortcuts: $0) }, close: close)
        }
    }
    @objc func showCommandsSettings() {
        showSheet { close in
            UserCommandsView(commands: workspace.userCommands, save: { [weak self] in self?.applyKeymap(commands: $0) }, close: close)
        }
    }

    /// Registry commands the palette reaches that have no case in `run(command:)` yet (1.4).
    func runRegistryExtra(_ id: String) {
        switch id {
        case "settings": showSettings()
        case "shortcutsSettings": showShortcutsSettings()
        case "open": open()
        case "openWith": openWith()
        case "enterPackage": enterPackage()
        case "cancelOp": cancelOperation()
        case "save": saveEditor()
        case "pbCopy": copyPB()
        case "pbPaste": paste()
        case "pbMove": pasteMove()
        case "copyPath": copyPath()
        case "selectAll": selectAll()
        case "deselectAll": deselectAll()
        case "filter": focusFilter()
        case "sortName": sortName()
        case "sortDate": sortDate()
        case "sortSize": sortSize()
        case "parent": parent()
        case "desktop": goDesktop()
        case "downloads": goDownloads()
        case "nextTab": nextTab()
        case "prevTab": prevTab()
        case "palette": palette()
        case "commandLine": focusCommandLine()
        case "toggleCommandLine": toggleCommandLine()
        case "toggleButtonBar": toggleButtonBar()
        case "insertName": insertName()
        default: if id.hasPrefix("user.") { runUserCommand(id: id) }
        }
    }
}
