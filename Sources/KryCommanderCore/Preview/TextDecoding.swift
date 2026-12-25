import Foundation

public enum TextEncoding: String, Sendable, Codable, Equatable { case utf8, utf8BOM, utf16LE, utf16BE, windows1250, isoLatin2 }

/// Decodes file bytes for preview/edit (M3-AC-05). UTF-8 (BOM optional) and BOM-marked UTF-16 only.
/// Legacy code pages (Windows-1250 / ISO-8859-2) are decoded only on request (`legacyFallback`, content search); no BOM-less UTF-16/UTF-32.
public enum TextDecoding {
    public static let previewLimit = 2 * 1024 * 1024

    public struct Decoded: Sendable, Equatable {
        public let text: String
        public let encoding: TextEncoding
        public let truncated: Bool
    }
    public enum Result: Sendable, Equatable { case text(Decoded), undecodable }

    public static func decode(_ data: Data, limit: Int = previewLimit, legacyFallback: Bool = false) -> Result {
        let truncated = data.count > limit
        var d = truncated ? data.prefix(limit) : data[...]
        let enc: TextEncoding
        if d.starts(with: [0xEF, 0xBB, 0xBF]) { enc = .utf8BOM; d = d.dropFirst(3) }
        else if d.starts(with: [0xFF, 0xFE]) { enc = .utf16LE; d = d.dropFirst(2) }
        else if d.starts(with: [0xFE, 0xFF]) { enc = .utf16BE; d = d.dropFirst(2) }
        else { enc = .utf8 }
        let s: String?
        switch enc {
        case .utf8, .utf8BOM:
            s = utf8(d, truncated: truncated)
        case .windows1250, .isoLatin2: s = nil     // only chosen below, after UTF-8 failed
        case .utf16LE, .utf16BE:
            // A cut can split a code unit or a surrogate pair: drop the odd byte, then try one unit less.
            var b = Data(d); if b.count % 2 == 1 { b.removeLast() }
            let e: String.Encoding = enc == .utf16LE ? .utf16LittleEndian : .utf16BigEndian
            s = String(data: b, encoding: e) ?? (truncated && b.count >= 2 ? String(data: b.dropLast(2), encoding: e) : nil)
        }
        if s == nil, legacyFallback, enc == .utf8 {
            // Not UTF-8: a single-byte Czech code page. Only for callers that ask (search); the preview and editor stay strict.
            let bytes = Data(d)
            let pick = LegacyEncoding.pick(bytes)
            let text = pick.decode(bytes)
            guard !text.unicodeScalars.contains("\0") else { return .undecodable }
            return .text(Decoded(text: text, encoding: pick == .windows1250 ? .windows1250 : .isoLatin2, truncated: truncated))
        }
        guard let s, !s.unicodeScalars.contains("\0") else { return .undecodable }
        return .text(Decoded(text: s, encoding: enc, truncated: truncated))
    }

    /// A cut may end inside a multi-byte scalar: allow dropping up to 3 trailing bytes when truncated.
    private static func utf8(_ d: Data.SubSequence, truncated: Bool) -> String? {
        for cut in 0...(truncated ? 3 : 0) where d.count >= cut {
            if let s = String(data: d.dropLast(cut), encoding: .utf8) { return s }
        }
        return nil
    }

    /// Bytes for `text` in `enc` (BOM included when the encoding has one).
    public static func encode(_ text: String, as enc: TextEncoding) -> Data {
        switch enc {
        case .utf8, .windows1250, .isoLatin2: return Data(text.utf8)   // legacy pages are never written back: the editor only loads strict text
        case .utf8BOM: return Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)
        case .utf16LE: return Data([0xFF, 0xFE]) + (text.data(using: .utf16LittleEndian) ?? Data())
        case .utf16BE: return Data([0xFE, 0xFF]) + (text.data(using: .utf16BigEndian) ?? Data())
        }
    }
}
