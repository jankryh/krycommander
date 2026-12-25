import Foundation

/// Pure name rules. Never touches the disk: callers pass the names that already exist.
public enum Naming {
    /// Case + NFC only (what a case-insensitive volume compares); a different diacritic is a different name.
    static func foldCaseNFC(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
    static func foldedSet(_ names: Set<String>) -> Set<String> { Set(names.map(FileInfo.fold)) }

    /// `existing` = names of the *other* items in the folder (exclude the item being renamed).
    public static func validate(_ name: String, existing: Set<String>) throws(CoreError) {
        if name.isEmpty || name.first!.isWhitespace || name.last!.isWhitespace || name == "." || name == ".." || name.contains("/") || name.contains(":")
            || name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) || name.utf8.count > 255 {
            throw .invalidName(name)
        }
        if foldedSet(existing).contains(FileInfo.fold(name)) { throw .alreadyExists(name) }
    }

    /// Base name without extension (inline rename pre-selects exactly this part, M2-AC-26).
    public static func stem(of name: String) -> String { split(name).stem }

    /// Stem and extension (with dot). A leading dot alone is not an extension (`.zshrc`).
    static func split(_ name: String) -> (stem: String, ext: String) {  // see also `stem(of:)`
        guard let i = name.lastIndex(of: "."), i != name.startIndex else { return (name, "") }
        return (String(name[..<i]), String(name[i...]))
    }

    /// Finder-style keep-both name: `name 2.ext`, `name 3.ext`, … (case-insensitive uniqueness).
    public static func uniqueName(_ name: String, existing: Set<String>) -> String {
        uniqueName(name, folded: foldedSet(existing))
    }

    /// Same, for an already folded set: O(1) per probe, so planners must use this in loops.
    static func uniqueName(_ name: String, folded taken: Set<String>) -> String {
        if !taken.contains(FileInfo.fold(name)) { return name }
        let (stem, ext) = split(name)
        var n = 2
        while taken.contains(FileInfo.fold("\(stem) \(n)\(ext)")) { n += 1 }
        return "\(stem) \(n)\(ext)"
    }

    // Version token (`v1`, `_ver3`, `verze2`, `rev7`) or a trailing `-N` / `_N`.
    private static let versionRE = try! NSRegularExpression(
        pattern: #"^(.*(?:^|[ _.\-])(?:verze|ver|rev|v)[ _\-]?)(\d+)$"#, options: [.caseInsensitive])
    private static let numberRE = try! NSRegularExpression(pattern: #"^(.*[-_])(\d+)$"#)
    private static let copyRE = try! NSRegularExpression(pattern: #"^(.*) copy(?: \d+)?$"#)

    private static func bump(_ stem: String) -> (prefix: String, number: Int)? {
        let range = NSRange(stem.startIndex..., in: stem)
        for re in [versionRE, numberRE] {
            if let m = re.firstMatch(in: stem, range: range),
               let p = Range(m.range(at: 1), in: stem), let d = Range(m.range(at: 2), in: stem),
               let n = Int(stem[d]) {
                return (String(stem[p]), n + 1)
            }
        }
        return nil
    }

    /// Extension is the last dot only: `a.tar.gz` -> `a.tar copy.gz` (accepted).
    public static func cloneName(_ name: String, existing: Set<String>) -> String {
        if name.isEmpty { return "copy" }
        let taken = foldedSet(existing)
        var (stem, ext) = split(name)
        if var b = bump(stem) {
            while taken.contains(FileInfo.fold("\(b.prefix)\(b.number)\(ext)")) { b.number += 1 }
            return "\(b.prefix)\(b.number)\(ext)"
        }
        if let m = copyRE.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)),
           let r = Range(m.range(at: 1), in: stem) { stem = String(stem[r]) }
        var candidate = "\(stem) copy\(ext)", n = 2
        while taken.contains(FileInfo.fold(candidate)) { candidate = "\(stem) copy \(n)\(ext)"; n += 1 }
        return candidate
    }
}
