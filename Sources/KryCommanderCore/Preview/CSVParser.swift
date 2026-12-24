import Foundation

public struct CSVTable: Sendable, Equatable {
    public var rows: [[String]]
    public var delimiter: Character
    public var truncated: Bool
}

/// RFC 4180 reader for the preview table (M3-AC-03). Works on unicode scalars because Swift
/// merges CR+LF into one Character.
public enum CSVParser {
    public static let maxRows = 10_000

    public static func parse(_ text: String, maxRows: Int = maxRows) -> CSVTable {
        let s = Array(text.unicodeScalars)
        let delim = detectDelimiter(s)
        var rows: [[String]] = [], row: [String] = [], field = String.UnicodeScalarView()
        var inQuotes = false, i = 0, hasContent = false, truncated = false
        func endField() { row.append(String(field)); field = .init() }
        while i < s.count {
            let c = s[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < s.count, s[i + 1] == "\"" { field.append(c); i += 1 } else { inQuotes = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty { inQuotes = true; hasContent = true }
            else if c == delim { endField(); hasContent = true }
            else if c == "\n" || c == "\r" {
                if c == "\r", i + 1 < s.count, s[i + 1] == "\n" { i += 1 }
                if hasContent || !field.isEmpty { endField(); rows.append(row) }
                else { rows.append([""]) }       // a blank line is an empty row
                row = []; hasContent = false
                if rows.count >= maxRows { truncated = i + 1 < s.count; break }
            } else { field.append(c) }
            i += 1
        }
        if !truncated, hasContent || !field.isEmpty { endField(); rows.append(row) }
        return CSVTable(rows: rows, delimiter: Character(delim), truncated: truncated)
    }

    /// Most frequent of `,` `;` tab in the first line outside quotes; ties and none → comma.
    static func detectDelimiter(_ s: [Unicode.Scalar]) -> Unicode.Scalar {
        var counts: [Unicode.Scalar: Int] = [",": 0, ";": 0, "\t": 0], q = false
        for c in s {
            if c == "\"" { q.toggle() } else if !q, c == "\n" || c == "\r" { break }
            else if !q, counts[c] != nil { counts[c]! += 1 }
        }
        var best: Unicode.Scalar = ","
        for d in [";", "\t"] as [Unicode.Scalar] where counts[d]! > counts[best]! { best = d }
        return best
    }
}
