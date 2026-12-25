import Foundation

public struct CommandSpec: Sendable, Equatable, Identifiable {
    public let id: String            // unique, also the AppKit dispatch key
    public let slash: String         // `/name`
    public let titleKey: String      // localization key (en + cs)
    public let shortcut: String?     // display only
    public init(_ id: String, slash: String, shortcut: String? = nil) {
        self.id = id; self.slash = slash; titleKey = "cmd.\(id)"; self.shortcut = shortcut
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
    ]

    public init() {}

    public static func byID(_ id: String) -> CommandSpec? { all.first { $0.id == id } }
    public static func bySlash(_ name: String) -> CommandSpec? {
        let n = FileInfo.fold(name) == "place" ? "fav" : FileInfo.fold(name)   // `/place`: the pre-1.3 name
        return all.first { $0.slash == n }
    }

    /// Ranks prefix > word start > substring over the localized `title` and the slash name.
    /// `title` maps a spec to its localized title (the app passes `L`, tests pass a table).
    public func match(_ query: String, title: (CommandSpec) -> String) -> [CommandSpec] {
        let q = FileInfo.fold(query.hasPrefix("/") ? String(query.dropFirst()) : query)
        if q.isEmpty { return Self.all }
        func rank(_ s: String) -> Int? {
            let f = FileInfo.fold(s)
            if f.hasPrefix(q) { return 0 }
            if f.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(q) }) { return 1 }
            return f.contains(q) ? 2 : nil
        }
        let scored: [(Int, Int, CommandSpec)] = Self.all.enumerated().compactMap { i, c in
            let r = [rank(title(c)), rank(c.slash)].compactMap { $0 }.min()
            return r.map { ($0, i, c) }
        }
        return scored.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }
}
