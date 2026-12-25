import Foundation

public struct ZipEntry: Sendable, Equatable {
    public let name: String
    public let size: Int64, compressedSize: Int64
    public let isDirectory: Bool, isEncrypted: Bool, isUnsafe: Bool
    public let method: UInt16
    /// Non-ZIP archives (tar listing): modification time, link flag and the exact name tar knows (for `-x` member patterns).
    public let modified: Date?, isLink: Bool, archiveName: String

    public init(name: String, size: Int64, compressedSize: Int64, isDirectory: Bool, isEncrypted: Bool, isUnsafe: Bool,
                method: UInt16, modified: Date? = nil, isLink: Bool = false, archiveName: String? = nil) {
        self.name = name; self.size = size; self.compressedSize = compressedSize; self.isDirectory = isDirectory
        self.isEncrypted = isEncrypted; self.isUnsafe = isUnsafe; self.method = method
        self.modified = modified; self.isLink = isLink; self.archiveName = archiveName ?? name
    }
}

/// Reads the End Of Central Directory + central directory only (no decompression). ADR 0002.
public enum ZipReader {
    public static func entries(of url: URL) throws(CoreError) -> [ZipEntry] {
        let data = try fs(url.path) { try Data(contentsOf: url, options: .mappedIfSafe) }
        return try entries(in: data, path: url.path)
    }

    static func entries(in d: Data, path: String) throws(CoreError) -> [ZipEntry] {
        func u16(_ o: Int) -> Int { Int(d[d.startIndex + o]) | Int(d[d.startIndex + o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        guard d.count >= 22 else { throw .corruptArchive(path) }
        // EOCD is within the last 22 + 65535 bytes (comment).
        var eocd = -1, i = d.count - 22
        while i >= max(0, d.count - 22 - 65_535) {
            if u32(i) == 0x0605_4b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw .corruptArchive(path) }
        if eocd >= 20, u32(eocd - 20) == 0x0706_4b50 { throw .unsupportedArchive(path) }      // ZIP64 locator
        let count = u16(eocd + 10), cdSize = u32(eocd + 12), cdOffset = u32(eocd + 16)
        if u16(eocd + 8) == 0xFFFF || count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            throw .unsupportedArchive(path)
        }
        if u16(eocd + 4) != 0 || u16(eocd + 6) != 0 { throw .unsupportedArchive(path) }       // split archive
        guard cdOffset + cdSize <= eocd else { throw .corruptArchive(path) }
        var out: [ZipEntry] = [], p = cdOffset
        for _ in 0..<count {
            guard p + 46 <= eocd, u32(p) == 0x0201_4b50 else { throw .corruptArchive(path) }
            let flags = u16(p + 8), method = UInt16(u16(p + 10))
            let csize = u32(p + 20), usize = u32(p + 24)
            let nl = u16(p + 28), el = u16(p + 30), cl = u16(p + 32)
            guard p + 46 + nl + el + cl <= eocd else { throw .corruptArchive(path) }
            if csize == 0xFFFF_FFFF || usize == 0xFFFF_FFFF { throw .unsupportedArchive(path) }
            let bytes = d.subdata(in: (d.startIndex + p + 46)..<(d.startIndex + p + 46 + nl))
            let name = decode(bytes, utf8: flags & 0x800 != 0)
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            // Symlink members (unix mode in the high 16 bits of external attributes) are never extracted: zip-slip via link + link/x.
            // Host 0 (MS-DOS) and 19 (macOS HFS) carry no unix mode; unzip honours the mode for every other host.
            let host = d[d.startIndex + p + 5]
            let isLink = host != 0 && host != 19 && (u32(p + 38) >> 16) & 0xF000 == 0xA000
            // Leading "-": Info-ZIP unzip parses options anywhere in argv.
            let unsafe = name.hasPrefix("/") || name.hasPrefix("-") || bytes.contains(0) || parts.contains("..") || name.contains("\\") || isLink
            out.append(ZipEntry(name: name, size: Int64(usize), compressedSize: Int64(csize), isDirectory: name.hasSuffix("/"),
                                isEncrypted: flags & 1 != 0, isUnsafe: unsafe, method: method))
            p += 46 + nl + el + cl
        }
        return out
    }

    /// UTF-8 when flagged, or when the bytes happen to be valid UTF-8 (many tools omit the flag); else CP437.
    private static func decode(_ b: Data, utf8: Bool) -> String {
        if let s = String(data: b, encoding: .utf8) { return s }
        // shortcut: own CP437 table because `String.Encoding.dosLatinUS` is missing in corelibs.
        let hi = Array("ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{00A0}")
        return String(b.map { $0 < 0x80 ? Character(UnicodeScalar($0)) : hi[Int($0) - 0x80] })
    }
}
