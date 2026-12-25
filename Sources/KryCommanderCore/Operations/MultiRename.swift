import Foundation

public enum RenameCase: String, Sendable, Codable, CaseIterable { case unchanged, lower, upper, firstUpper }

/// Everything the Multi-Rename sheet remembers (V13-AC-37). A 1.2 workspace file has none of it: defaults apply.
public struct MultiRenameSpec: Sendable, Codable, Equatable {
    public var nameMask = "[N]", extMask = "[E]"
    public var search = "", replace = ""
    public var regex = false, caseSensitive = false, replaceAll = true
    public var caseMode = RenameCase.unchanged
    public var counterStart = 1, counterStep = 1, counterDigits = 1
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case nameMask, extMask, search, replace, regex, caseSensitive, replaceAll, caseMode, counterStart, counterStep, counterDigits
    }
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        nameMask = try c.decodeIfPresent(String.self, forKey: .nameMask) ?? "[N]"
        extMask = try c.decodeIfPresent(String.self, forKey: .extMask) ?? "[E]"
        search = try c.decodeIfPresent(String.self, forKey: .search) ?? ""
        replace = try c.decodeIfPresent(String.self, forKey: .replace) ?? ""
        regex = try c.decodeIfPresent(Bool.self, forKey: .regex) ?? false
        caseSensitive = try c.decodeIfPresent(Bool.self, forKey: .caseSensitive) ?? false
        replaceAll = try c.decodeIfPresent(Bool.self, forKey: .replaceAll) ?? true
        caseMode = try c.decodeIfPresent(RenameCase.self, forKey: .caseMode) ?? .unchanged
        counterStart = try c.decodeIfPresent(Int.self, forKey: .counterStart) ?? 1
        counterStep = try c.decodeIfPresent(Int.self, forKey: .counterStep) ?? 1
        counterDigits = try c.decodeIfPresent(Int.self, forKey: .counterDigits) ?? 1
    }
}

public struct RenameItem: Sendable, Equatable {
    public let url: URL, modified: Date, isDirectory: Bool
    public init(url: URL, modified: Date, isDirectory: Bool = false) { self.url = url; self.modified = modified; self.isDirectory = isDirectory }
    public var name: String { url.lastPathComponent }
}

public enum RenameStatus: String, Sendable, Equatable { case ok, unchanged, invalid, duplicate, exists }

public struct RenameRow: Sendable, Equatable {
    public let item: RenameItem, newName: String, status: RenameStatus
    /// Why the row is flagged (nil for ok / unchanged).
    public let reason: CoreError?
}

public enum MultiRename {
    /// Regex work is capped: the user types the pattern (V13: bounded in size and in matcher steps).
    public static let maxPatternLength = 200
    /// Digits the counter field accepts (`newName` clamps to the same range).
    public static let digitsRange = 1...20
    /// Counter start and step bounds: far beyond any real batch, small enough that start + index * step never overflows.
    public static let counterRange = -999_999_999...999_999_999
    /// Counter fields: digits, start and step clamped to range; a step of 0 would give every file the same number, so it becomes 1.
    public static func sanitized(_ s: MultiRenameSpec) -> MultiRenameSpec {
        var s = s
        s.counterDigits = min(max(s.counterDigits, digitsRange.lowerBound), digitsRange.upperBound)
        s.counterStart = min(max(s.counterStart, counterRange.lowerBound), counterRange.upperBound)
        s.counterStep = min(max(s.counterStep, counterRange.lowerBound), counterRange.upperBound)
        if s.counterStep == 0 { s.counterStep = 1 }
        return s
    }
    static let regexStepBudget = 2_000

    /// `start + index * step` without trapping: an unsanitized spec (hand-edited workspace file) saturates instead of crashing.
    static func counter(start: Int, step: Int, index: Int) -> Int {
        let (product, o1) = index.multipliedReportingOverflow(by: step)
        let (sum, o2) = start.addingReportingOverflow(product)
        if o1 || o2 { return (step < 0) != (index < 0) ? Int.min : Int.max }
        return sum
    }

    /// New name of item number `index` (0-based, pane order). Masks → search & replace → case conversion.
    public static func newName(_ item: RenameItem, index: Int, spec: MultiRenameSpec, timeZone: TimeZone = .current) throws(CoreError) -> String {
        let digits = max(1, min(spec.counterDigits, 20))
        let nameMask = try RenameMask.parse(spec.nameMask, counterDigits: digits)
        let extMask = try RenameMask.parse(spec.extMask, counterDigits: digits)
        let (stem, dotExt) = item.isDirectory ? (item.name, "") : Naming.split(item.name)
        let ctx = RenameContext(name: stem, ext: String(dotExt.dropFirst()), parent: item.url.deletingLastPathComponent().lastPathComponent,
                                modified: item.modified, counter: counter(start: spec.counterStart, step: spec.counterStep, index: index), timeZone: timeZone)
        let n = try nameMask.render(ctx), e = try extMask.render(ctx)
        var out = e.isEmpty ? n : n + "." + e
        out = try searchReplace(out, spec)
        switch spec.caseMode {
        case .unchanged: break
        case .lower: out = out.lowercased()
        case .upper: out = out.uppercased()
        case .firstUpper: if let f = out.first { out = String(f).uppercased() + out.dropFirst() }
        }
        return out
    }

    static func searchReplace(_ s: String, _ spec: MultiRenameSpec) throws(CoreError) -> String {
        guard !spec.search.isEmpty else { return s }
        guard spec.regex else {
            let opts: String.CompareOptions = spec.caseSensitive ? [.literal] : [.caseInsensitive]
            var out = "", rest = s[...]
            while let r = rest.range(of: spec.search, options: opts) {
                out += rest[..<r.lowerBound] + spec.replace
                rest = rest[r.upperBound...]
                if !spec.replaceAll { break }
            }
            return out + rest
        }
        guard spec.search.count <= maxPatternLength else { throw .invalidMask("regex: too long") }
        let re: NSRegularExpression
        do { re = try NSRegularExpression(pattern: spec.search, options: spec.caseSensitive ? [] : [.caseInsensitive]) }
        catch { throw .invalidMask("regex: \(spec.search)") }
        let ns = s as NSString
        var matches: [NSTextCheckingResult] = [], steps = 0, aborted = false
        re.enumerateMatches(in: s, options: [.reportProgress], range: NSRange(location: 0, length: ns.length)) { m, flags, stop in
            if flags.contains(.progress) {
                steps += 1
                if steps > regexStepBudget { aborted = true; stop.pointee = true }
                return
            }
            guard let m else { return }
            matches.append(m)
            if !spec.replaceAll { stop.pointee = true }   // first match only
        }
        if aborted { throw .invalidMask("regex: too complex") }
        // All on NSString/NSRange, template expanded here: a match may split a grapheme, and Foundation's own
        // replacementString / replaceMatches trap on that (Swift String index out of bounds). Supports `$N` and `\x`.
        let tpl = Array(spec.replace.unicodeScalars)
        var out = "", last = 0
        for m in matches {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            var i = 0
            while i < tpl.count {
                let c = tpl[i]; i += 1
                if c == "\\" { if i < tpl.count { out.unicodeScalars.append(tpl[i]); i += 1 } }   // a trailing `\` is dropped, like Foundation
                else if c == "$", i < tpl.count, (0x30...0x39).contains(tpl[i].value) {
                    // The first digit always names the group (out of range = empty); more digits only extend a non-zero group that exists.
                    var g = Int(tpl[i].value) - 0x30; i += 1
                    while g > 0, i < tpl.count, (0x30...0x39).contains(tpl[i].value), g * 10 + Int(tpl[i].value) - 0x30 < m.numberOfRanges { g = g * 10 + Int(tpl[i].value) - 0x30; i += 1 }
                    guard g < m.numberOfRanges else { continue }
                    let r = m.range(at: g)
                    if r.location != NSNotFound { out += ns.substring(with: r) }
                } else { out.unicodeScalars.append(c) }
            }
            last = NSMaxRange(m.range)
        }
        return out + ns.substring(from: last)
    }

    /// One row per item, in the given (pane) order. `existing` = every name in the folder; items not in the batch stay untouched.
    public static func preview(items: [RenameItem], spec: MultiRenameSpec, existing: Set<String>,
                               existingIn: [String: Set<String>] = [:],
                               timeZone: TimeZone = .current) throws(CoreError) -> [RenameRow] {
        let names = try items.enumerated().map { (i, it) throws(CoreError) in try newName(it, index: i, spec: spec, timeZone: timeZone) }
        let fold = Naming.foldCaseNFC
        // Branch view: items of different folders never clash; every key carries the item's own folder.
        func folder(_ it: RenameItem) -> String { it.url.deletingLastPathComponent().standardizedFileURL.path }
        func key(_ it: RenameItem, _ n: String) -> String { folder(it) + "\u{0}" + fold(n) }
        var untouched = Set<String>()
        for f in Set(items.map(folder)) {
            let inFolder = Set(items.filter { folder($0) == f }.map(\.name))
            for n in (existingIn[f] ?? existing).subtracting(inFolder) { untouched.insert(f + "\u{0}" + fold(n)) }
        }
        var count: [String: Int] = [:]
        for (it, n) in zip(items, names) { count[key(it, n), default: 0] += 1 }
        // Unchanged items also keep their name, so a changed row aiming at it is a duplicate too.
        var keep: [String: Int] = [:]
        for (it, n) in zip(items, names) where it.name == n { keep[key(it, n)] = 1 }
        return zip(items, names).map { it, n in
            let f = key(it, n)
            if it.name == n { return RenameRow(item: it, newName: n, status: .unchanged, reason: nil) }
            do { try Naming.validate(n, existing: []) }
            catch { return RenameRow(item: it, newName: n, status: .invalid, reason: (error as? CoreError) ?? .invalidName(n)) }
            if count[f]! > 1 { return RenameRow(item: it, newName: n, status: .duplicate, reason: .alreadyExists(n)) }
            if keep[f] != nil { return RenameRow(item: it, newName: n, status: .duplicate, reason: .alreadyExists(n)) }
            if untouched.contains(f) { return RenameRow(item: it, newName: n, status: .exists, reason: .alreadyExists(n)) }
            return RenameRow(item: it, newName: n, status: .ok, reason: nil)
        }
    }

    /// Start is allowed only when nothing is flagged and at least one row changes.
    public static func canStart(_ rows: [RenameRow]) -> Bool {
        !rows.contains { $0.status == .invalid || $0.status == .duplicate || $0.status == .exists }
            && rows.contains { $0.status == .ok }
    }

    /// The (item, new name) pairs the plan is built from: changed rows only.
    public static func pairs(_ rows: [RenameRow]) -> [(URL, String)] {
        rows.filter { $0.status == .ok }.map { ($0.item.url, $0.newName) }
    }
}
