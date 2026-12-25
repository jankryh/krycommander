import Foundation

/// Archive kinds the panes can open (ADR 0002 for ZIP, ADR 0008 for the rest). Only ZIP is writable.
public enum ArchiveFormat: String, Sendable, Codable, CaseIterable {
    case zip, tar, tarGz, tarBz2, tarXz, sevenZip, rar, iso, cpio, xar

    /// Longest suffix first, so `.tar.gz` wins over a plain `.gz`.
    private static let suffixes: [(String, ArchiveFormat)] = [
        (".tar.gz", .tarGz), (".tgz", .tarGz), (".tar.bz2", .tarBz2), (".tbz2", .tarBz2), (".tbz", .tarBz2),
        (".tar.xz", .tarXz), (".txz", .tarXz), (".tar", .tar), (".zip", .zip), (".7z", .sevenZip),
        (".rar", .rar), (".iso", .iso), (".cpio", .cpio), (".xar", .xar),
    ]

    /// By file name, case-insensitive; a plain `.gz` / `.bz2` / `.xz` stream is not an archive here (nil).
    public static func detect(_ name: String) -> ArchiveFormat? {
        let n = name.lowercased()
        return suffixes.first { n.hasSuffix($0.0) && n.count > $0.0.count }?.1
    }
    public static func detect(_ url: URL) -> ArchiveFormat? { detect(url.lastPathComponent) }

    public var canCreate: Bool { [.zip, .tarGz, .tarXz, .sevenZip].contains(self) }
    public var isReadOnly: Bool { self != .zip }

    public var fileExtension: String {
        switch self {
        case .zip: "zip"
        case .tar: "tar"
        case .tarGz: "tar.gz"
        case .tarBz2: "tar.bz2"
        case .tarXz: "tar.xz"
        case .sevenZip: "7z"
        case .rar: "rar"
        case .iso: "iso"
        case .cpio: "cpio"
        case .xar: "xar"
        }
    }

    public static let creatable: [ArchiveFormat] = allCases.filter(\.canCreate)
}
