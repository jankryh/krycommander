import Foundation

/// Exact argv + environment for the system `tar` (bsdtar). No shell string, ever. ADR 0008.
/// Runs through the same `ZipRunner` as the ZIP tools; the app executes it with `Process`.
public enum ArchiveCommand {
    public static let executable = "/usr/bin/tar"
    /// Seconds before the app stops a listing (SIGTERM, SIGKILL after 2 s).
    public static let listTimeout: TimeInterval = 60
    /// Stable `-tv` format (ADR 0008). Known limit: bsdtar skips non-ASCII names of 7z and xar archives in this locale.
    static let locale = "C"

    /// `tar -t -v -f <archive>`
    public static func list(_ archive: URL) -> ZipCommand {
        ZipCommand(executable: executable, arguments: ["-t", "-v", "-f", archive.path], cwd: nil, environment: ["LC_ALL": locale])
    }

    /// `tar -x -f <archive> -C <staging> --no-same-owner --no-same-permissions --no-recursion -- <members…>`.
    /// `--no-recursion`: a directory member extracts itself only, so members the plan skipped as unsafe never come back through it.
    /// No `-P`: bsdtar's own refusal of absolute and `..` paths stays on. Members are the exact names from the listing, glob-escaped.
    public static func extract(archive: URL, members: [String], into staging: URL) -> ZipCommand {
        ZipCommand(executable: executable,
                   arguments: ["-x", "-f", archive.path, "-C", staging.path, "--no-same-owner", "--no-same-permissions", "--no-recursion", "--"]
                       + members.map(ZipCommand.escapeGlob),
                   cwd: nil, environment: ["LC_ALL": locale])
    }

    /// `tar -c (-z | -J | --format 7zip) -f <archive> -C <parent> -- ./<name>…`. The `./` prefix stops names that start with
    /// `-` or `@` from being read as options or archive includes. `COPYFILE_DISABLE` keeps `._` AppleDouble members out.
    public static func create(format: ArchiveFormat, parent: URL, names: [String], archive: URL) -> ZipCommand {
        let mode: [String] = switch format {
        case .tarGz: ["-z"]
        case .tarXz: ["-J"]
        default: ["--format", "7zip"]
        }
        return ZipCommand(executable: executable,
                          arguments: ["-c"] + mode + ["-f", archive.path, "-C", parent.path, "--"] + names.map { "./" + $0 },
                          cwd: nil, environment: ["LC_ALL": locale, "COPYFILE_DISABLE": "1"])
    }

    /// nil = success. Encrypted archives get their own message; anything else is a corrupt archive (first 500 characters kept).
    public static func classify(status: Int32, stderr: String, archive: String = "") -> CoreError? {
        if status == 0 { return nil }
        if stderr.contains("ncrypt") || stderr.contains("assphrase") { return .encryptedArchive(archive) }
        return .corruptArchive(String(stderr.prefix(500)))
    }
}
