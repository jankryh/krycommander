import AppKit
import KryCommanderCore

/// Usage log glue (X-AC-01/03): the writer actor lives in Core, the app only feeds typed events.
@MainActor final class Usage {
    let writer: UsageLogWriter
    let directory: URL
    static let enabledKey = "usage.enabled", promptsKey = "usage.prompts"

    init(base: URL) {
        directory = base.appendingPathComponent("usage", isDirectory: true)
        let d = UserDefaults.standard
        writer = UsageLogWriter(directory: directory, enabled: d.object(forKey: Self.enabledKey) as? Bool ?? true,
                                recordPrompts: d.object(forKey: Self.promptsKey) as? Bool ?? true)   // prompts default on; user can turn off
        Task { [writer] in await writer.prune(); await writer.log(.appStart) }
    }
    func log(_ e: UsageEvent) { Task { [writer] in await writer.log(e) } }

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
    var recordsPrompts: Bool { UserDefaults.standard.object(forKey: Self.promptsKey) as? Bool ?? true }
    func set(enabled: Bool, prompts: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey); UserDefaults.standard.set(prompts, forKey: Self.promptsKey)
        Task { [writer] in await writer.configure(enabled: enabled, recordPrompts: prompts) }
    }
    func deleteAll() { Task { [writer] in await writer.deleteAll() } }

    /// `/usage`: writes the Markdown report next to the logs and reveals it.
    func exportReport() -> URL? {
        let md = UsageReport.render(directory: directory)
        let out = directory.appendingPathComponent("report.md")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard (try? md.write(to: out, atomically: true, encoding: .utf8)) != nil else { return nil }
        NSWorkspace.shared.activateFileViewerSelecting([out]); return out
    }
}

/// External launchers (X-AC-05). Script text and quoting come from Core; this only spawns.
@MainActor enum ExternalTools {
    static func openVSCode(_ folder: URL) -> String? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: LaunchCommand.vsCodeBundleID) else { return L("launch.missing", "VS Code") }
        NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        return nil
    }

    /// Terminal.app at the folder (`open -a Terminal <folder>` starts a shell there).
    static func openTerminal(_ folder: URL) -> String? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return L("launch.missing", "Terminal") }
        NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        return nil
    }

    /// Claude Code / Codex: a `.command` file (opened by Terminal) that cds and execs the CLI.
    static func openTool(_ tool: LaunchTool, _ folder: URL) -> String? {
        do {
            let script = try LaunchCommand.terminalScript(tool: tool, folder: folder)
            // Terminal has long read earlier launchers; drop those older than an hour (only our own files).
            let tmp = FileManager.default.temporaryDirectory
            for n in (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? [] where n.hasPrefix("krycommander-") && n.hasSuffix(".command") {
                let p = tmp.appendingPathComponent(n)
                if let m = try? p.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, -m.timeIntervalSinceNow > 3600 { unlink(p.path) }
            }
            let f = tmp.appendingPathComponent("krycommander-\(tool.rawValue)-\(UUID().uuidString).command")
            try script.write(to: f, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.path)
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return L("launch.missing", "Terminal") }
            NSWorkspace.shared.open([f], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            return nil
        } catch let e as CoreError { return message(for: e) }
        catch { return L("launch.failed", tool.rawValue, error.localizedDescription) }
    }
}
