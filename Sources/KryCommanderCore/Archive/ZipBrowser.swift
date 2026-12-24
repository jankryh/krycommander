import Foundation

/// Turns ZIP central-directory entries into pane `Entry` rows for one virtual folder (`prefix` = "" or "dir/").
/// Row URLs are `archive#member` pseudo paths so the pane's name-based state works unchanged.
public enum ZipBrowser {
    public static func entries(_ all: [ZipEntry], in prefix: String, archive: URL, modified: Date) -> [Entry] {
        var seen = Set<String>(), out: [Entry] = []
        for e in all where e.name.hasPrefix(prefix) && e.name != prefix && !e.isUnsafe {
            let rest = e.name.dropFirst(prefix.count)
            let first = String(rest.split(separator: "/").first ?? "")
            guard !first.isEmpty, seen.insert(first).inserted else { continue }
            let isDir = e.isDirectory || rest.contains("/")
            let member = prefix + first + (isDir ? "/" : "")
            let size = isDir ? nil : e.size
            out.append(Entry(url: archive.appendingPathExtension("member").appendingPathComponent(member), name: first,
                             kind: isDir ? .directory : .file, size: size, modified: modified, isHidden: first.hasPrefix("."),
                             isPackage: false, mark: FileMark(device: 0, inode: 0, size: size ?? 0, modified: modified)))
        }
        return out
    }

    /// Member path (`dir/file.txt`) of an entry produced by `entries`.
    public static func member(of entry: Entry, archive: URL) -> String {
        let base = archive.appendingPathExtension("member").path + "/"
        return entry.url.path.hasPrefix(base) ? String(entry.url.path.dropFirst(base.count)) + (entry.kind == .directory ? "/" : "") : entry.name
    }
}
