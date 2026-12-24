import Foundation

/// Parses `tar -t -v -f` (bsdtar, `LC_ALL=C`) output into archive entries. Does not run `tar`. ADR 0008.
/// Fails closed: one line that does not parse makes the whole listing `corruptArchive`.
public enum TarListing {
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    // type, mode, links, owner+group (may contain spaces), size or "major,minor", month, day, time or year, name
    private static let line = try! NSRegularExpression(pattern:
        #"^([-dlhpcbsD?])([-rwxsStTlL?]{9})[+@.]?\s+(\d+)\s+(.+?)\s+(\d+(?:,\s*\d+)?)\s+(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+(\d{1,2})\s+(\d{2}:\d{2}|\d{4})\s(.*)$"#)

    /// `referenceYear` completes dates printed as `Mon dd hh:mm` (bsdtar omits the year for recent files). With `today`,
    /// a date that would lie more than a day in the future belongs to the year before.
    public static func parse(_ text: String, referenceYear: Int, today: Date? = nil,
                             timeZone: TimeZone = .current) throws(CoreError) -> [ZipEntry] {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        var out: [ZipEntry] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let l = String(raw)
            let ns = l as NSString
            guard let m = line.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) else { throw .corruptArchive(l) }
            func g(_ i: Int) -> String { ns.substring(with: m.range(at: i)) }
            let type = g(1).first!
            // Device lines carry "major,minor" instead of a size.
            guard let size = Int64(g(5)) ?? (type == "c" || type == "b" ? 0 : nil) else { throw .corruptArchive(l) }
            let date = date(month: g(6), day: g(7), timeOrYear: g(8), ref: referenceYear, today: today, cal: cal)
            guard let date else { throw .corruptArchive(l) }

            var rest = g(9)
            if type == "l", let r = rest.range(of: " -> ") { rest = String(rest[..<r.lowerBound]) }
            if type == "h", let r = rest.range(of: " link to ") { rest = String(rest[..<r.lowerBound]) }
            guard let name = decode(rest) else { throw .corruptArchive(l) }

            var stripped = name.text
            while stripped.hasPrefix("./") { stripped.removeFirst(2) }
            if stripped == "." || (stripped.isEmpty && !name.text.isEmpty) { continue }   // the archive root ("./")
            let isDir = type == "d" || stripped.hasSuffix("/")
            var clean = stripped
            while clean.hasSuffix("/") { clean.removeLast() }
            let parts = clean.split(separator: "/", omittingEmptySubsequences: false)
            let unsafe = name.hasNUL || !name.validUTF8 || name.text.isEmpty || clean.isEmpty
                || name.text.hasPrefix("/") || clean.hasPrefix("/") || clean.hasPrefix("-")
                || parts.contains("..") || (type != "-" && type != "d")
            out.append(ZipEntry(name: isDir ? clean + "/" : clean, size: size, compressedSize: 0, isDirectory: isDir,
                                isEncrypted: false, isUnsafe: unsafe, method: 0,
                                modified: date, isLink: type == "l" || type == "h", archiveName: name.text))
        }
        return out
    }

    private static func date(month: String, day: String, timeOrYear: String, ref: Int, today: Date?, cal: Calendar) -> Date? {
        guard let mo = months.firstIndex(of: month).map({ $0 + 1 }), let d = Int(day) else { return nil }
        var c = DateComponents(); c.month = mo; c.day = d
        if timeOrYear.contains(":") {
            let hm = timeOrYear.split(separator: ":").compactMap { Int($0) }
            guard hm.count == 2 else { return nil }
            c.hour = hm[0]; c.minute = hm[1]; c.year = ref
            guard var date = cal.date(from: c) else { return nil }
            if let today, date.timeIntervalSince(today) > 86_400 { c.year = ref - 1; date = cal.date(from: c) ?? date }
            return date
        }
        guard let y = Int(timeOrYear) else { return nil }
        c.year = y
        return cal.date(from: c)
    }

    /// bsdtar escapes non-printable bytes as `\ooo` and a backslash as `\\`; raw UTF-8 (other locales) passes through.
    private static func decode(_ s: String) -> (text: String, hasNUL: Bool, validUTF8: Bool)? {
        var bytes: [UInt8] = [], i = s.unicodeScalars.startIndex
        let u = s.unicodeScalars
        while i < u.endIndex {
            let c = u[i]
            if c == "\\" {
                let j = u.index(after: i)
                guard j < u.endIndex else { return nil }
                if u[j] == "\\" { bytes.append(0x5C); i = u.index(after: j); continue }
                // C escapes for control characters; they decode to bytes below 0x20, which marks the entry unsafe.
                if let b = ["n": 0x0A, "t": 0x09, "r": 0x0D, "a": 0x07, "b": 0x08, "f": 0x0C, "v": 0x0B][String(u[j])] {
                    bytes.append(UInt8(b)); i = u.index(after: j); continue
                }
                var v = 0, k = j, n = 0
                while n < 3, k < u.endIndex, let d = u[k].properties.numericType != nil ? Int(String(u[k])) : nil, d < 8 {
                    v = v * 8 + d; k = u.index(after: k); n += 1
                }
                guard n == 3, v < 256 else { return nil }
                bytes.append(UInt8(v)); i = k
            } else {
                bytes.append(contentsOf: Array(String(c).utf8)); i = u.index(after: i)
            }
        }
        if let text = String(validating: bytes, as: UTF8.self) { return (text, bytes.contains { $0 < 0x20 }, true) }
        return (String(decoding: bytes, as: UTF8.self), bytes.contains { $0 < 0x20 }, false)
    }
}
