import Foundation

public struct FileMark: Sendable, Hashable, Codable {
    public let device: UInt64, inode: UInt64, size: Int64, modified: Date
    public init(device: UInt64, inode: UInt64, size: Int64, modified: Date) {
        self.device = device; self.inode = inode; self.size = size; self.modified = modified
    }
    /// Placeholder for items that do not exist yet (new folder).
    public static let none = FileMark(device: 0, inode: 0, size: 0, modified: Date(timeIntervalSince1970: 0))

    /// Fingerprint of the item itself (symlinks are not followed).
    public static func of(_ url: URL) throws(CoreError) -> FileMark {
        try FileInfo.read(url).mark
    }
}

public enum EntryKind: String, Sendable, Codable { case file, directory, symlink }

public struct Entry: Sendable, Hashable, Identifiable {
    public var id: String { name }
    public let url: URL, name: String, kind: EntryKind
    public let size: Int64?            // nil for directories
    public let modified: Date, isHidden: Bool, isPackage: Bool, mark: FileMark
    public init(url: URL, name: String, kind: EntryKind, size: Int64?, modified: Date,
                isHidden: Bool, isPackage: Bool, mark: FileMark) {
        self.url = url; self.name = name; self.kind = kind; self.size = size; self.modified = modified
        self.isHidden = isHidden; self.isPackage = isPackage; self.mark = mark
    }
}

/// One `lstat`-style read of an item (shared by listing, marks and planning).
struct FileInfo {
    let kind: EntryKind
    let mark: FileMark

    static func read(_ url: URL) throws(CoreError) -> FileInfo {
        let a = try fs(url.path) { try FileManager().attributesOfItem(atPath: url.path) }
        let type = a[.type] as? FileAttributeType
        let kind: EntryKind = type == .typeDirectory ? .directory : type == .typeSymbolicLink ? .symlink : .file
        let mark = FileMark(device: (a[.systemNumber] as? NSNumber)?.uint64Value ?? 0,
                            inode: (a[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
                            size: (a[.size] as? NSNumber)?.int64Value ?? 0,
                            modified: (a[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0))
        return FileInfo(kind: kind, mark: mark)
    }

    /// Case/diacritic-folded key used for case-insensitive (APFS-like) comparisons.
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
