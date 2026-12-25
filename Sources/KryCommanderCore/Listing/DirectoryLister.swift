import Foundation

public struct DirectoryLister: Sendable {
    public init() {}

    static let packageExtensions: Set<String> = ["app", "bundle", "framework", "plugin", "appex", "xpc",
                                                 "prefpane", "saver", "kext", "qlgenerator", "mdimporter"]

    /// Folder to enter when the user opens `entry`: itself for a real folder, the resolved target for a
    /// symlink pointing at a folder (Total Commander style "cd" into the link), `nil` otherwise.
    /// The returned URL keeps the link path, so `..` goes back to where the user came from.
    public static func folderTarget(of entry: Entry) -> URL? {
        switch entry.kind {
        case .directory: return entry.isPackage ? nil : entry.url
        case .file: return nil
        case .symlink:
            var isDir: ObjCBool = false   // fileExists follows the link
            guard FileManager().fileExists(atPath: entry.url.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return entry.url
        }
    }

    public func list(_ folder: URL, showHidden: Bool) throws(CoreError) -> [Entry] {
        let fm = FileManager()
        guard fm.fileExists(atPath: folder.path) else { throw .notFound(folder.path) }
        let names = try fs(folder.path) { try fm.contentsOfDirectory(atPath: folder.path) }
        var out: [Entry] = []
        out.reserveCapacity(names.count)
        for name in names {
            let hidden = name.hasPrefix(".")
            if hidden && !showHidden { continue }
            let url = folder.appendingPathComponent(name)
            guard let info = try? FileInfo.read(url) else { continue }   // vanished while listing
            let pkg = info.kind == .directory
                && Self.packageExtensions.contains(url.pathExtension.lowercased())
            out.append(Entry(url: url, name: name, kind: info.kind,
                             size: info.kind == .directory ? nil : info.mark.size,
                             modified: info.mark.modified, isHidden: hidden, isPackage: pkg, mark: info.mark,
                             created: info.created, permissions: info.permissions, owner: info.owner))
        }
        return out
    }
}
