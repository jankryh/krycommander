import Foundation

public struct CommandSpec: Sendable, Equatable, Identifiable {
    public let id: String            // unique, also the AppKit dispatch key
    public let slash: String         // `/name`
    public let titleKey: String      // localization key (en + cs)
    public let shortcut: String?     // default chord (`KeyChord` text)
    /// Literal title of a user command; built-ins use `titleKey`.
    public let title: String?
    public init(_ id: String, slash: String, shortcut: String? = nil, title: String? = nil) {
        self.id = id; self.slash = slash; titleKey = "cmd.\(id)"; self.shortcut = shortcut; self.title = title
    }
}

public struct SlashCommand: Sendable, Equatable {
    public let name: String, argument: String
}

public enum SlashParser {
    /// `/rename new name.txt` → (`rename`, `new name.txt`). nil when the text is not a slash command.
    public static func parse(_ text: String) -> SlashCommand? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("/"), t.count > 1 else { return nil }
        let body = t.dropFirst()
        guard let sp = body.firstIndex(where: \.isWhitespace) else { return SlashCommand(name: String(body), argument: "") }
        return SlashCommand(name: String(body[..<sp]),
                            argument: body[sp...].trimmingCharacters(in: .whitespaces))
    }
}

public struct CommandRegistry: Sendable {
    public static let all: [CommandSpec] = [
        .init("copy", slash: "copy", shortcut: "⇧⌘C"), .init("move", slash: "move", shortcut: "⇧⌘M"),
        .init("rename", slash: "rename", shortcut: "⇧⌘R"), .init("multiRename", slash: "multirename"), .init("sync", slash: "sync"), .init("connectServer", slash: "connect", shortcut: "⌘K"),
        .init("volumesLeft", slash: "drivel", shortcut: "⌃⌘1"), .init("volumesRight", slash: "driver", shortcut: "⌃⌘2"), .init("newFolder", slash: "mkdir", shortcut: "⇧⌘N"),
        .init("clone", slash: "clone", shortcut: "⌘D"), .init("trash", slash: "trash", shortcut: "⌘⌫"),
        .init("refresh", slash: "refresh", shortcut: "⌘R"), .init("hidden", slash: "hidden", shortcut: "⇧⌘."),
        .init("newTab", slash: "tab", shortcut: "⌘T"), .init("reopenTab", slash: "reopen", shortcut: "⇧⌘T"), .init("closeTab", slash: "closetab", shortcut: "⌘W"),
        .init("back", slash: "back", shortcut: "⌘["), .init("forward", slash: "forward", shortcut: "⌘]"),
        .init("goTo", slash: "goto", shortcut: "⇧⌘G"), .init("search", slash: "search", shortcut: "⇧⌘F"),
        .init("undo", slash: "undo", shortcut: "⌘Z"), .init("operations", slash: "operations"),
        .init("jobs", slash: "jobs", shortcut: "⌥⌘J"),
        .init("sizes", slash: "sizes", shortcut: "⌘L"), .init("zoomIn", slash: "zoomin", shortcut: "⌘="),
        .init("zoomOut", slash: "zoomout", shortcut: "⌘-"), .init("zoomReset", slash: "zoom0", shortcut: "⌘0"),
        .init("toggleRail", slash: "rail", shortcut: "⌥⌘S"), .init("addPlace", slash: "fav", shortcut: "^⌘T"),
        .init("zip", slash: "zip", shortcut: "⇧⌘A"), .init("home", slash: "home", shortcut: "⇧⌘H"),
        .init("quickLook", slash: "preview", shortcut: "⌘Y"),
        .init("togglePreview", slash: "peek", shortcut: "⌥⌘P"), .init("edit", slash: "edit", shortcut: "⌘E"),
        .init("openVSCode", slash: "code"), .init("openTerminal", slash: "terminal", shortcut: "⌥⌘T"),
        .init("openClaude", slash: "claude"), .init("openCodex", slash: "codex"), .init("usageReport", slash: "usage"),
        .init("ask", slash: "ask"), .init("aiProposal", slash: "proposal"),
        .init("viewBrief", slash: "brief", shortcut: "⌥⌘1"), .init("viewFull", slash: "full", shortcut: "⌥⌘2"),
        .init("viewTree", slash: "tree", shortcut: "⌥⌘3"), .init("viewThumbnails", slash: "thumbs", shortcut: "⌥⌘4"),
        .init("findInFiles", slash: "grep", shortcut: "⌥⌘F"), .init("compareFiles", slash: "diff"),
        .init("sftpDisconnect", slash: "disconnect"),   // 1.5: closes the SFTP connection of the active pane (no default chord)
        .init("findDuplicates", slash: "dupes"), .init("gitColumn", slash: "git"),   // 1.5 part B: no default chord
        .init("splitFile", slash: "split"), .init("joinFiles", slash: "join"), .init("colorSettings", slash: "colors"),   // 1.5 part C: no default chord
        // main-menu key equivalents (1.4): the registry is the one source for menus, Settings and Help
        .init("settings", slash: "settings", shortcut: "⌘,"), .init("shortcutsSettings", slash: "shortcuts"),
        .init("enterPackage", slash: "package", shortcut: "⌥⌘↓"), .init("cancelOp", slash: "cancel", shortcut: "⌘."),
        .init("save", slash: "save", shortcut: "⌘S"), .init("pbCopy", slash: "pbcopy", shortcut: "⌘C"),
        .init("pbPaste", slash: "paste", shortcut: "⌘V"), .init("pbMove", slash: "pastemove", shortcut: "⌥⌘V"),
        .init("copyPath", slash: "copypath", shortcut: "⌥⌘C"), .init("selectAll", slash: "selectall", shortcut: "⌘A"),
        .init("deselectAll", slash: "deselect", shortcut: "⌥⌘A"), .init("filter", slash: "filter", shortcut: "⌘F"),
        .init("sortName", slash: "sortname", shortcut: "⌘1"), .init("sortDate", slash: "sortdate", shortcut: "⌘2"),
        .init("sortSize", slash: "sortsize", shortcut: "⌘3"), .init("parent", slash: "parent", shortcut: "⌘↑"),
        .init("desktop", slash: "desktop", shortcut: "⇧⌘D"), .init("downloads", slash: "downloads", shortcut: "⌥⌘L"),
        .init("nextTab", slash: "nexttab", shortcut: "⌃⇥"), .init("prevTab", slash: "prevtab", shortcut: "⌃⇧⇥"),
        .init("palette", slash: "palette", shortcut: "⇧⌘P"),
        .init("open", slash: "open", shortcut: "↩"), .init("openWith", slash: "openwith", shortcut: "⇧↩"),
        .init("branchView", slash: "branch", shortcut: "⌘B"), .init("checksum", slash: "checksum"), .init("verifyChecksum", slash: "verify"),
        .init("cloudDownload", slash: "download"), .init("cloudEvict", slash: "evict"),
        .init("commandLine", slash: "cmdline", shortcut: "⌥⌘K"), .init("toggleCommandLine", slash: "cmdbar"),   // 1.6
        .init("insertName", slash: "insertname", shortcut: "⌘↩"),   // 1.6: Total Commander's Ctrl+Enter
        .init("toggleButtonBar", slash: "buttonbar"),   // 1.7: no default chord
    ]

    /// Built-ins followed by the user's commands (ADR 0012).
    public let commands: [CommandSpec]

    public init() { commands = Self.all }

    public init(user: [UserCommand]) {
        var slashes = Set(Self.all.map(\.slash))
        commands = Self.all + user.map { u in
            let base = UserCommand.slug(u.name)
            var s = base, n = 2
            while slashes.contains(s) { s = "\(base)\(n)"; n += 1 }
            slashes.insert(s)
            return CommandSpec(u.commandID, slash: s, title: u.name)
        }
    }

    public func spec(id: String) -> CommandSpec? { commands.first { $0.id == id } }
    public func spec(slash name: String) -> CommandSpec? {
        let n = FileInfo.fold(name)
        return Self.bySlash(n) ?? commands.first { $0.slash == n }
    }

    public static func byID(_ id: String) -> CommandSpec? { all.first { $0.id == id } }
    public static func bySlash(_ name: String) -> CommandSpec? {
        let n = FileInfo.fold(name) == "place" ? "fav" : FileInfo.fold(name)   // `/place`: the pre-1.3 name
        return all.first { $0.slash == n }
    }

    /// Ranks prefix > word start > substring over the localized `title` and the slash name.
    /// `title` maps a spec to its localized title (the app passes `L`, tests pass a table).
    public func match(_ query: String, title localized: (CommandSpec) -> String) -> [CommandSpec] {
        let q = FileInfo.fold(query.hasPrefix("/") ? String(query.dropFirst()) : query)
        if q.isEmpty { return commands }
        func rank(_ s: String) -> Int? {
            let f = FileInfo.fold(s)
            if f.hasPrefix(q) { return 0 }
            if f.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(q) }) { return 1 }
            return f.contains(q) ? 2 : nil
        }
        let scored: [(Int, Int, CommandSpec)] = commands.enumerated().compactMap { i, c in
            let r = [rank(c.title ?? localized(c)), rank(c.slash)].compactMap { $0 }.min()
            return r.map { ($0, i, c) }
        }
        return scored.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }
}
