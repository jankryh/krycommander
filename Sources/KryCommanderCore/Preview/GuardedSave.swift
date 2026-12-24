import Foundation

public enum LineEnding: String, Sendable, Codable, Equatable { case lf, crlf }

/// Text as loaded for the editor. `original` is exactly what was on disk; `text` always uses `\n`.
public struct LoadedText: Sendable, Equatable {
    public let url: URL
    public let original: Data
    public let text: String
    public let encoding: TextEncoding
    public let lineEnding: LineEnding

    /// The state after a successful save (new baseline for the stale check).
    public func rebased(onto bytes: Data, text: String) -> LoadedText {
        LoadedText(url: url, original: bytes, text: text, encoding: encoding, lineEnding: lineEnding)
    }
}

/// Guarded text saving (M3-AC-07): refuses stale, undecodable, oversized or invalid-JSON writes,
/// keeps BOM, line ending and permissions, writes via temp file + rename.
public enum GuardedSave {
    public static let editLimit = TextDecoding.previewLimit

    public static func load(_ url: URL) throws(CoreError) -> LoadedText {
        // Read at most editLimit + 1 bytes: a multi-GB file is refused without being loaded.
        let data = try fs(url.path) {
            let h = try FileHandle(forReadingFrom: url)
            defer { try? h.close() }
            return try h.read(upToCount: editLimit + 1) ?? Data()
        }
        guard data.count <= editLimit, case .text(let d) = TextDecoding.decode(data), !d.truncated else {
            throw CoreError.notEditable(url.path)
        }
        let crlf = d.text.components(separatedBy: "\r\n").count - 1
        let lf = d.text.components(separatedBy: "\n").count - 1 - crlf
        let text = d.text.replacingOccurrences(of: "\r\n", with: "\n")
        return LoadedText(url: url, original: data, text: text, encoding: d.encoding, lineEnding: crlf > lf ? .crlf : .lf)
    }

    /// Writes `newText` and returns the bytes now on disk.
    @discardableResult
    public static func save(_ loaded: LoadedText, newText: String) throws(CoreError) -> Data {
        let path = loaded.url.path
        // Resolve a symlink so the link itself is not replaced by a regular file.
        let target = loaded.url.resolvingSymlinksInPath()
        let onDisk = try fs(path) { try Data(contentsOf: target) }
        // shortcut: the stale check and the rename are not atomic together; a write in that gap is not caught.
        guard onDisk == loaded.original else { throw CoreError.changedOnDisk(path) }
        if target.pathExtension.lowercased() == "json", case .invalid = JSONFormatter.pretty(newText) {
            throw CoreError.invalidContent(path)
        }
        var body = newText.replacingOccurrences(of: "\r\n", with: "\n")
        if loaded.lineEnding == .crlf { body = body.replacingOccurrences(of: "\n", with: "\r\n") }
        let bytes = TextDecoding.encode(body, as: loaded.encoding)
        try fs(path) {
            let fm = FileManager()
            // shortcut: temp file + rename gives a new inode; hard links, owner, xattrs and Finder tags are not carried over. Upgrade to in-place write + fsync if that matters.
            let attrs = try fm.attributesOfItem(atPath: target.path)
            let tmp = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).krysave-\(UUID().uuidString)")
            do {
                try bytes.write(to: tmp)
                if let perm = attrs[.posixPermissions] { try fm.setAttributes([.posixPermissions: perm], ofItemAtPath: tmp.path) }
                guard rename(tmp.path, target.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            } catch { unlink(tmp.path); throw error }      // only our own temp file
        }
        return bytes
    }
}
