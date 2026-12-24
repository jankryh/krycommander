import Foundation

public enum LaunchTool: String, Sendable, CaseIterable { case claude, codex }

/// Text and argv for the external launchers (X-AC-04). Quoting lives here, the app only spawns.
public enum LaunchCommand {
    /// POSIX single-quote escaping: `it's` → `'it'\''s'`.
    public static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// A `.command` script that cds into `folder` and `exec`s the tool. Folders with control characters
    /// (newline, CR, NUL, …) are refused rather than escaped.
    public static func terminalScript(tool: LaunchTool, folder: URL) throws(CoreError) -> String {
        let p = folder.path
        guard !p.isEmpty, !p.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw CoreError.invalidName(p.debugDescription)
        }
        return "#!/bin/bash\ncd \(shellQuote(p)) || exit 1\nexec \(tool.rawValue)\n"
    }

    public static let vsCodeBundleID = "com.microsoft.VSCode"
}
