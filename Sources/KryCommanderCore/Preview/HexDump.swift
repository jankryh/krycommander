import Foundation

/// Hex viewer rows: `00000010  48 65 6C 6C 6F 0A ..  |Hello.|` (offset, 16 bytes with a gap after 8, ASCII).
public enum HexDump {
    public static let bytesPerRow = 16

    /// 8 hex digits, 16 for files of 4 GiB or more.
    public static func offsetWidth(fileSize: Int64) -> Int { fileSize >= 1 << 32 ? 16 : 8 }

    public static func row(_ bytes: [UInt8], offset: Int64, offsetWidth: Int = 8) -> String {
        let digits = Array("0123456789ABCDEF")
        var hex = ""
        for i in 0..<bytesPerRow {
            if i == 8 { hex += " " }
            if i < bytes.count { hex.append(digits[Int(bytes[i] >> 4)]); hex.append(digits[Int(bytes[i] & 15)]) } else { hex += "  " }
            hex += " "
        }
        let ascii = String(bytes.prefix(bytesPerRow).map { $0 >= 0x20 && $0 <= 0x7E ? Character(UnicodeScalar($0)) : "." })
        let off = String(offset, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, offsetWidth - off.count)) + off + "  " + hex + " |" + ascii + "|"
    }
}

/// Virtual rows over a file of any size: a row reads only its own page; the last `cacheLimit` pages stay in memory.
public final class HexPager: @unchecked Sendable {   // the cache is guarded by `lock`
    public typealias Reader = @Sendable (_ offset: Int64, _ length: Int) throws -> Data
    public static let cacheLimit = 8
    public let size: Int64, pageSize: Int
    private let reader: Reader
    private let lock = NSLock()
    private var pages: [Int64: Data] = [:], order: [Int64] = []   // order: least recently used first

    /// `isPlaceholder`: the item is not downloaded (ADR 0013): no rows, the reader is never called.
    public init(size: Int64, pageSize: Int = 64 * 1024, isPlaceholder: Bool = false, reader: @escaping Reader) {
        let size = isPlaceholder ? 0 : size
        self.size = max(0, size); self.pageSize = max(HexDump.bytesPerRow, pageSize / HexDump.bytesPerRow * HexDump.bytesPerRow); self.reader = reader
    }

    public var rowCount: Int64 { (size + 15) / 16 }
    public var offsetWidth: Int { HexDump.offsetWidth(fileSize: size) }

    /// Bytes of row `index`; nil past the end.
    public func bytes(_ index: Int64) throws -> [UInt8]? {
        guard index >= 0, index < rowCount else { return nil }
        let start = index * 16, page = start / Int64(pageSize)
        let data = try self.page(page)
        let local = Int(start - page * Int64(pageSize))
        guard local < data.count else { return [] }
        return Array(data[(data.startIndex + local)..<(data.startIndex + min(local + 16, data.count))])
    }

    public func row(_ index: Int64) throws -> String? {
        try bytes(index).map { HexDump.row($0, offset: index * 16, offsetWidth: offsetWidth) }
    }

    private func page(_ n: Int64) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        if let d = pages[n] { order.removeAll { $0 == n }; order.append(n); return d }
        let want = Int(min(Int64(pageSize), size - n * Int64(pageSize)))
        let d = try reader(n * Int64(pageSize), want)
        pages[n] = d; order.append(n)
        while order.count > Self.cacheLimit { pages[order.removeFirst()] = nil }
        return d
    }

    /// Go to offset: decimal (`31`, `1 000`) or `0x1F`; past the end clamps to the last byte; negative or garbage → nil.
    public static func parseOffset(_ text: String, size: Int64) -> Int64? {
        let t = text.filter { !$0.isWhitespace && $0 != "_" && $0 != "," }.lowercased()
        let hex = t.hasPrefix("0x")
        let digits = hex ? String(t.dropFirst(2)) : t
        guard !digits.isEmpty, digits.allSatisfy({ hex ? $0.isHexDigit : ($0 >= "0" && $0 <= "9") }) else { return nil }
        let last = max(0, size - 1)
        guard let v = Int64(digits, radix: hex ? 16 : 10) else { return last }   // valid digits, too big for Int64: past the end
        return min(v, last)
    }

    /// Row that contains `offset`.
    public static func row(containing offset: Int64) -> Int64 { max(0, offset) / 16 }
}
