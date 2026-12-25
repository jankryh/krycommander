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
    /// Row key: `relativeDir/name` in branch view, the plain name everywhere else.
    public var id: String { relativeDir.isEmpty ? name : relativeDir + "/" + name }
    public let url: URL, name: String, kind: EntryKind
    public let size: Int64?            // nil for directories
    public let modified: Date, isHidden: Bool, isPackage: Bool, mark: FileMark
    /// 1.4 extra columns: creation date (nil where the volume has none), permission bits (`0o755`), owner account.
    public let created: Date?, permissions: UInt16?, owner: String?
    /// Branch view: folder of the item relative to the branch root (`""` in a normal listing).
    public let relativeDir: String
    public init(url: URL, name: String, kind: EntryKind, size: Int64?, modified: Date,
                isHidden: Bool, isPackage: Bool, mark: FileMark,
                created: Date? = nil, permissions: UInt16? = nil, owner: String? = nil, relativeDir: String = "") {
        self.url = url; self.name = name; self.kind = kind; self.size = size; self.modified = modified
        self.isHidden = isHidden; self.isPackage = isPackage; self.mark = mark
        self.created = created; self.permissions = permissions; self.owner = owner; self.relativeDir = relativeDir
    }
}

/// One `lstat`-style read of an item (shared by listing, marks and planning).
struct FileInfo {
    let kind: EntryKind
    let mark: FileMark
    var created: Date? = nil, permissions: UInt16? = nil, owner: String? = nil

    static func read(_ url: URL) throws(CoreError) -> FileInfo {
        let a = try fs(url.path) { try FileManager().attributesOfItem(atPath: url.path) }
        let type = a[.type] as? FileAttributeType
        let kind: EntryKind = type == .typeDirectory ? .directory : type == .typeSymbolicLink ? .symlink : .file
        let mark = FileMark(device: (a[.systemNumber] as? NSNumber)?.uint64Value ?? 0,
                            inode: (a[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
                            size: (a[.size] as? NSNumber)?.int64Value ?? 0,
                            modified: (a[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0))
        return FileInfo(kind: kind, mark: mark, created: a[.creationDate] as? Date,
                        permissions: (a[.posixPermissions] as? NSNumber).map { UInt16(truncatingIfNeeded: $0.intValue & 0o7777) },
                        owner: owner(from: a))
    }

    /// Account name, else the uid number (a uid without an account, e.g. a stick from another Mac).
    static func owner(from a: [FileAttributeKey: Any]) -> String? {
        (a[.ownerAccountName] as? String) ?? (a[.ownerAccountID] as? NSNumber).map { "\($0)" }
    }

    /// Case/diacritic-folded key used for case-insensitive (APFS-like) comparisons.
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
