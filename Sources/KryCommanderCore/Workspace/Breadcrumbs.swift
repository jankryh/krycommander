import Foundation

public struct Crumb: Sendable, Equatable {
    public let name: String, url: URL
    public init(_ name: String, _ url: URL) { self.name = name; self.url = url }
}

public enum Breadcrumbs {
    /// `/Users/x` → `/`, `Users`, `x`. For `/Volumes/Disk/x` the first crumb is `Disk` (the volume root).
    public static func components(for url: URL) -> [Crumb] {
        let parts = url.standardizedFileURL.pathComponents          // ["/", "Users", "x"]
        var out: [Crumb] = []
        var path = "/"
        var i = 1
        if parts.count >= 3, parts[1] == "Volumes" {
            path = "/Volumes/" + parts[2]
            out.append(Crumb(parts[2], URL(fileURLWithPath: path, isDirectory: true)))
            i = 3
        } else {
            out.append(Crumb("/", URL(fileURLWithPath: "/", isDirectory: true)))
        }
        while i < parts.count {
            path = (path as NSString).appendingPathComponent(parts[i])
            out.append(Crumb(parts[i], URL(fileURLWithPath: path, isDirectory: true)))
            i += 1
        }
        return out
    }
}

public enum PathInput {
    /// Expands `~` and `~/x`; relative input is taken as relative to `base`.
    public static func expand(_ text: String, home: URL, base: URL? = nil) -> URL {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t == "~" { return home }
        if t.hasPrefix("~/") { return home.appendingPathComponent(String(t.dropFirst(2))).standardizedFileURL }
        if t.hasPrefix("/") || base == nil { return URL(fileURLWithPath: t).standardizedFileURL }
        return base!.appendingPathComponent(t).standardizedFileURL
    }

    /// Tab completion for the go-to field: folder names under the typed parent that start with the typed stem.
    public static func completions(for text: String, home: URL) -> [String] {
        let expanded = expand(text.isEmpty ? "/" : text, home: home)
        let endsWithSlash = text.hasSuffix("/") || text.isEmpty
        let parent = endsWithSlash ? expanded : expanded.deletingLastPathComponent()
        let stem = endsWithSlash ? "" : FileInfo.fold(expanded.lastPathComponent)
        let fm = FileManager()
        guard let names = try? fm.contentsOfDirectory(atPath: parent.path) else { return [] }
        return names.sorted().filter { n in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: parent.appendingPathComponent(n).path, isDirectory: &isDir) && isDir.boolValue
                && FileInfo.fold(n).hasPrefix(stem)
        }.map { parent.appendingPathComponent($0).path }
    }
}
