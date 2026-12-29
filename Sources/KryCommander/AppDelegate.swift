import AppKit
import KryCommanderCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    var wc: MainWindowController!

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        _ = AppLanguage.atLaunch   // freeze the launch language before Settings can change it
        // Appearance (System/Light/Dark, default Dark) is applied by MainWindowController from the saved workspace.
        wc = MainWindowController()
        NSApp.mainMenu = buildMenu()
        wc.showWindow(nil)
        updater = Updater(wc)
        wc.onUpdatesChanged = { [weak self] in self?.updater?.schedule() }
        updater?.start()
        NSApp.activate()
    }
    var updater: Updater?
    @objc func checkForUpdates() { Task { await updater?.check(manual: true) } }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    /// `krycommander://` links (V15-AC-35); the validation is Core, nothing here touches files.
    func application(_ application: NSApplication, open urls: [URL]) { for u in urls { wc.handleAutomation(u) } }

    /// No `ssh` master is left behind after quitting (V15-AC-20).
    func applicationWillTerminate(_ n: Notification) { wc.sftpShutdown() }

    /// Quit with running or queued jobs: ask, cancel on confirm and wait up to 5 s for the journal end lines (ADR 0007).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard wc.ops.isRunning else { return .terminateNow }
        let a = NSAlert(); a.messageText = L("jobs.quit.title"); a.informativeText = L("jobs.quit.text")
        a.addButton(withTitle: L("jobs.quit.confirm")); a.addButton(withTitle: L("review.cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        Task { @MainActor in await wc.ops.cancelAllAndWait(); NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    /// Chords of the menu being built: registry defaults plus the user's overrides (ADR 0011).
    private var map = ShortcutMap()
    private var usedIDs: Set<String> = []

    /// Rebuilds the menu bar after Settings changed shortcuts or user commands.
    func rebuildMenu() { NSApp.mainMenu = buildMenu() }

    private func item(_ title: String, _ sel: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        var key = key, mods = mods
        // the first menu item of a registry command takes its chord from the map; a duplicate item keeps its fixed alias
        if let id = Self.commandID(forMenu: title), usedIDs.insert(id).inserted {
            if let c = map.chord(for: id) { (key, mods) = c.menuKeyEquivalent } else { key = "" }
        }
        let i = NSMenuItem(title: L(title), action: sel, keyEquivalent: key)
        i.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        i.target = sel == #selector(AppDelegate.about) || sel == #selector(AppDelegate.shortcuts) || sel == #selector(AppDelegate.checkForUpdates) ? self : wc
        return i
    }

    private func buildMenu() -> NSMenu {
        map = ShortcutMap(registry: CommandRegistry(user: wc.workspace.userCommands).commands, overrides: wc.workspace.shortcuts)
        usedIDs = []
        let bar = NSMenu()
        func add(_ title: String?, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title.map { L($0) } ?? "")
            items.forEach(m.addItem)
            let host = NSMenuItem(); host.submenu = m; bar.addItem(host)
        }
        let quit = NSMenuItem(title: L("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        add(nil, [item("menu.about", #selector(about)), item("menu.checkUpdates", #selector(checkForUpdates)), .separator(),
                  item("menu.settings", #selector(MainWindowController.showSettings), ","), .separator(), quit])
        let back = "\u{8}"          // Backspace key equivalent
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        add("menu.file", [
            item("menu.open", #selector(MainWindowController.open), "\r", []),
            item("menu.openWith", #selector(MainWindowController.openWith), "\r", [.shift]),
            item("menu.enterPackage", #selector(MainWindowController.enterPackage), down, [.command, .option]),
            item("menu.quickLook", #selector(MainWindowController.quickLook as (MainWindowController) -> () -> Void), "y"),
            .separator(),
            item("menu.copy", #selector(MainWindowController.copyToOther), "C", [.command, .shift]),
            item("menu.move", #selector(MainWindowController.moveToOther), "M", [.command, .shift]),
            item("menu.rename", #selector(MainWindowController.rename), "R", [.command, .shift]),
            item("menu.multiRename", #selector(MainWindowController.multiRename)),
            item("menu.newFolder", #selector(MainWindowController.newFolder), "N", [.command, .shift]),
            item("menu.clone", #selector(MainWindowController.clone), "d"),
            item("menu.trash", #selector(MainWindowController.trashTargets), back, [.command]),
            item("menu.cancelOp", #selector(MainWindowController.cancelOperation as (MainWindowController) -> () -> Void), "."),
            .separator(),
            item("menu.editFile", #selector(MainWindowController.editFile), "e"),
            item("menu.save", #selector(MainWindowController.saveEditor), "s"),
            .separator(),
            item("menu.openVSCode", #selector(MainWindowController.openVSCode)),
            item("menu.openTerminal", #selector(MainWindowController.openTerminal), "t", [.command, .option]),
            item("menu.openClaude", #selector(MainWindowController.openClaude)),
            item("menu.openCodex", #selector(MainWindowController.openCodex))])
        add("menu.edit", [
            item("menu.undo", #selector(MainWindowController.undoLast), "z"),
            .separator(),
            item("menu.pbCopy", #selector(MainWindowController.copyPB), "c"),
            item("menu.pbPaste", #selector(MainWindowController.paste), "v"),
            item("menu.pbMove", #selector(MainWindowController.pasteMove), "v", [.command, .option]),
            item("menu.copyPath", #selector(MainWindowController.copyPath), "c", [.command, .option]),
            .separator(),
            item("menu.selectAll", #selector(MainWindowController.selectAll as (MainWindowController) -> () -> Void), "a"),
            item("menu.deselectAll", #selector(MainWindowController.deselectAll), "a", [.command, .option]),
            item("menu.filter", #selector(MainWindowController.focusFilter), "f")])
        add("menu.view", [
            item("menu.viewBrief", #selector(MainWindowController.viewBrief), "1", [.command, .option]),
            item("menu.viewFull", #selector(MainWindowController.viewFull), "2", [.command, .option]),
            item("menu.viewTree", #selector(MainWindowController.viewTree), "3", [.command, .option]),
            item("menu.viewThumbnails", #selector(MainWindowController.viewThumbnails), "4", [.command, .option]),
            .separator(),
            item("menu.sortName", #selector(MainWindowController.sortName), "1"),
            item("menu.sortDate", #selector(MainWindowController.sortDate), "2"),
            item("menu.sortSize", #selector(MainWindowController.sortSize), "3"),
            item("menu.hidden", #selector(MainWindowController.toggleHidden), ".", [.command, .shift]),
            item("menu.branchView", #selector(MainWindowController.branchView)),
            item("menu.gitColumn", #selector(MainWindowController.toggleGitColumn)),
            item("menu.toggleCommandLine", #selector(MainWindowController.toggleCommandLine)),
            item("menu.toggleButtonBar", #selector(MainWindowController.toggleButtonBar)),
            item("menu.commandLine", #selector(MainWindowController.focusCommandLine)),
            item("menu.insertName", #selector(MainWindowController.insertName)),
            item("menu.refresh", #selector(MainWindowController.refresh), "r"),
            item("menu.folderSizes", #selector(MainWindowController.folderSizes), "l"),
            .separator(),
            item("menu.zoomIn", #selector(MainWindowController.zoomIn), "="),
            item("menu.zoomOut", #selector(MainWindowController.zoomOut), "-"),
            item("menu.zoomReset", #selector(MainWindowController.zoomReset), "0"),
            .separator(),
            item("menu.preview", #selector(MainWindowController.togglePreview), "p", [.command, .option])])
        add("menu.go", [
            item("menu.back", #selector(MainWindowController.goBack), "[", [.command]),
            item("menu.forward", #selector(MainWindowController.goForward), "]", [.command]),
            item("menu.goTo", #selector(MainWindowController.goToFolder), "G", [.command, .shift]),
            item("menu.volumesLeft", #selector(MainWindowController.volumesLeft), "1", [.command, .control]),
            item("menu.volumesRight", #selector(MainWindowController.volumesRight), "2", [.command, .control]),
            .separator(),
        ] + (1...9).map { n in   // Ctrl+1...9: favorite n in the active pane (Ctrl+Cmd+1/2 are the volume popups)
            let i = item("menu.favorite", #selector(MainWindowController.jumpFavorite(_:)), String(n), [.control]); i.title = L("menu.favorite", n); i.tag = n; return i
        } + [
            .separator(),
            item("menu.parent", #selector(MainWindowController.parent), up),
            item("menu.home", #selector(MainWindowController.goHome), "H", [.command, .shift]),
            item("menu.desktop", #selector(MainWindowController.goDesktop), "D", [.command, .shift]),
            item("menu.downloads", #selector(MainWindowController.goDownloads), "l", [.command, .option])])
        add("menu.workspace", [
            item("menu.newTab", #selector(MainWindowController.newTab), "t"),
            item("menu.closeTab", #selector(MainWindowController.closeTab), "w"),
            item("menu.reopenTab", #selector(MainWindowController.reopenTab), "t", [.command, .shift]),
            item("menu.nextTab", #selector(MainWindowController.nextTab), "\t", [.control]),
            item("menu.prevTab", #selector(MainWindowController.prevTab), "\t", [.control, .shift]),
            item("menu.nextTab", #selector(MainWindowController.nextTab), "]", [.command, .shift]),
            item("menu.prevTab", #selector(MainWindowController.prevTab), "[", [.command, .shift]),
            .separator(),
            item("menu.operations", #selector(MainWindowController.showOperations)),
            item("menu.jobs", #selector(MainWindowController.showJobs), "j", [.command, .option]),
            item("menu.zip", #selector(MainWindowController.zipAction), "A", [.command, .shift]),
            item("menu.sync", #selector(MainWindowController.compareFolders)),
            item("menu.connect", #selector(MainWindowController.connectToServer), "k"),
            item("menu.search", #selector(MainWindowController.search), "F", [.command, .shift]),
            item("menu.findInFiles", #selector(MainWindowController.findInFiles), "f", [.command, .option]),
            item("menu.findDuplicates", #selector(MainWindowController.findDuplicates)),
            item("menu.splitFile", #selector(MainWindowController.splitFile)),
            item("menu.joinFiles", #selector(MainWindowController.joinFiles)),
            item("menu.compareFiles", #selector(MainWindowController.compareFiles)),
            item("menu.checksum", #selector(MainWindowController.calculateChecksum)),
            item("menu.verifyChecksum", #selector(MainWindowController.verifyChecksum as (MainWindowController) -> () -> Void)),
            item("menu.cloudDownload", #selector(MainWindowController.cloudDownload)),
            item("menu.cloudEvict", #selector(MainWindowController.cloudEvict)),
            item("menu.rail", #selector(MainWindowController.toggleRail), "s", [.command, .option]),
            item("menu.addPlace", #selector(MainWindowController.addPlace), "t", [.command, .control]),
            item("menu.palette", #selector(MainWindowController.palette), "P", [.command, .shift])])
        if !wc.workspace.userCommands.isEmpty {
            add("menu.commands", wc.workspace.userCommands.map { u in
                let i = NSMenuItem(title: u.name, action: #selector(MainWindowController.runUserCommandItem(_:)), keyEquivalent: "")
                i.target = wc; i.representedObject = u.commandID
                if let c = map.chord(for: u.commandID) { (i.keyEquivalent, i.keyEquivalentModifierMask) = c.menuKeyEquivalent }
                return i
            })
        }
        add("menu.help", [item("menu.shortcuts", #selector(shortcuts))])
        return bar
    }

    /// Tab / Shift+Tab are handled by the focused pane (PaneViewController.handleKey).
    @objc func about() {
        let info = Bundle.main.infoDictionary ?? [:]
        let credits = NSAttributedString(string: [
            L("about.build", info["CFBundleVersion"] as? String ?? "?"),
            L("about.commit", info["KryCommanderCommit"] as? String ?? "?"),
            L("about.date", info["KryCommanderBuildDate"] as? String ?? "?")].joined(separator: "\n"),
            attributes: [.foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 11)])
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "KryCommander",
            .applicationVersion: info["CFBundleShortVersionString"] as? String ?? "?",
            .version: info["CFBundleVersion"] as? String ?? "?",
            .credits: credits])
    }
    /// Help > Keyboard Shortcuts: lists every menu item that has a key equivalent, generated from the menu itself.
    @objc func shortcuts() {
        var lines: [String] = []
        for top in NSApp.mainMenu?.items ?? [] {
            guard let menu = top.submenu else { continue }
            let rows = menu.items.filter { !$0.keyEquivalent.isEmpty }.map { "\(Self.chord($0))\t\($0.title)" }
            if !rows.isEmpty { lines.append((menu.title.isEmpty ? "KryCommander" : menu.title).uppercased()); lines += rows; lines.append("") }
        }
        let a = NSAlert(); a.messageText = L("menu.shortcuts")
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 380))
        text.string = lines.joined(separator: "\n"); text.isEditable = false; text.drawsBackground = false
        text.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let scroll = NSScrollView(frame: text.frame); scroll.documentView = text; scroll.hasVerticalScroller = true
        a.accessoryView = scroll; a.runModal()
    }
    private static func chord(_ i: NSMenuItem) -> String {
        let m = i.keyEquivalentModifierMask
        var s = (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "")
        let names: [String: String] = ["\r": "↩", "\t": "⇥", "\u{8}": "⌫", "\u{7f}": "⌫", " ": "Space"]
        let k = i.keyEquivalent
        if let n = names[k] { s += n }
        else if let u = k.unicodeScalars.first, (0xF700...0xF8FF).contains(u.value) {
            s += [0xF700: "↑", 0xF701: "↓", 0xF702: "←", 0xF703: "→"][u.value] ?? "?"
        } else { s += k.uppercased() }
        return s.padding(toLength: 8, withPad: " ", startingAt: 0)
    }
}
