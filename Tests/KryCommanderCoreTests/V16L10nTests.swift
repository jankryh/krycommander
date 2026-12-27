import Testing
import Foundation
@testable import KryCommanderCore

/// V16-AC-24: string completeness. Pure functions over the two `.strings` files so a mutant can be fed to them.
@Suite struct V16L10nTests {
    typealias Table = [String: String]

    static func table(_ lang: String) throws -> Table {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/\(lang).lproj/Localizable.strings")
        let text = try String(contentsOf: url, encoding: .utf8)
        let re = try NSRegularExpression(pattern: #"^"([^"]+)"\s*=\s*"((?:[^"\\]|\\.)*)";\s*$"#, options: .anchorsMatchLines)
        var t = Table()
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            t[String(text[Range(m.range(at: 1), in: text)!])] = String(text[Range(m.range(at: 2), in: text)!])
        }
        return t
    }

    /// `%@ %d %lld %1$@ %%` in order; `%%` is not a specifier.
    static func specifiers(_ s: String) -> [String] {
        let re = try! NSRegularExpression(pattern: #"%(?:\d+\$)?(?:ll|l|h)?[@dDuUfsScC]"#)
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { String(s[Range($0.range, in: s)!]) }
    }

    /// Keys of the form `base.one|few|many`: every base needs all three.
    static func incompletePlurals(_ t: Table) -> [String] {
        var forms: [String: Set<String>] = [:]
        for k in t.keys {
            for f in ["one", "few", "many"] where k.hasSuffix("." + f) { forms[String(k.dropLast(f.count + 1)), default: []].insert(f) }
        }
        return forms.filter { $0.value.count != 3 && !$0.value.isSubset(of: ["one"]) }.keys.sorted()   // `.one` alone is a single-item variant (job.copy.one)
    }

    static func sourceKeys() throws -> Set<String> {
        let re = try NSRegularExpression(pattern: #"\bL\("([A-Za-z0-9_.]+)""#)
        var out = Set<String>()
        for f in try FileManager.default.contentsOfDirectory(atPath: V15AppSourceTests.dir.path) where f.hasSuffix(".swift") {
            let t = try V15AppSourceTests.text(f)
            for m in re.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
                let k = String(t[Range(m.range(at: 1), in: t)!])
                if !k.hasSuffix(".") { out.insert(k) }   // `L("col." + x)` builds the key at run time
            }
        }
        return out
    }

    /// Same in both languages on purpose: brand names, units, algorithms, symbols.
    static let sameInBoth: Set<String> = ["OK", "Git", "Hex", "Text", "AI", "Anthropic", "Model", "[AI]", "Commit %@", "smb://nas.local/share",
        "100 MiB", "650 MiB (CD)", "700 MiB (CD)", "4 GiB − 1 B (FAT32)"]

    static func untranslated(en: Table, cs: Table) -> [String] {
        en.filter { k, v in cs[k] == v && v.contains { $0.isLetter } && !sameInBoth.contains(v) }.keys.sorted()
    }

    @Test("V16-AC-24 every L(\"key\") literal in the app exists in en and cs")
    func sourceKeysExist() throws {
        let en = try Self.table("en"), cs = try Self.table("cs")
        for k in try Self.sourceKeys() { #expect(en[k] != nil && cs[k] != nil, "missing key \(k)") }
    }

    @Test("V16-AC-24 same format specifiers in the same order in en and cs")
    func specifiersMatch() throws {
        let en = try Self.table("en"), cs = try Self.table("cs")
        for (k, v) in en { #expect(Self.specifiers(v) == Self.specifiers(cs[k] ?? ""), "\(k): \(v) / \(cs[k] ?? "-")") }
    }

    @Test("V16-AC-24 every counted noun has .one, .few and .many in en and cs")
    func pluralsComplete() throws {
        #expect(Self.incompletePlurals(try Self.table("en")) == [])
        #expect(Self.incompletePlurals(try Self.table("cs")) == [])
    }

    @Test("V16-AC-24 no Czech value is the English text, except the allow-list")
    func csTranslated() throws {
        #expect(Self.untranslated(en: try Self.table("en"), cs: try Self.table("cs")) == [])
    }

    @Test("V16-AC-24 mutants: a missing cs key, a swapped specifier and a dropped .few are all caught")
    func mutants() throws {
        let en = try Self.table("en"), cs = try Self.table("cs")
        var m = cs; m["job.sftp.download.few"] = nil
        #expect(Self.incompletePlurals(m) == ["job.sftp.download"])
        m = cs; m["job.sftp.download.one"] = cs["job.sftp.download.one"]!.replacingOccurrences(of: "%@", with: "%d")
        #expect(Self.specifiers(m["job.sftp.download.one"]!) != Self.specifiers(en["job.sftp.download.one"]!))
        m = cs; m["sftp.hostKey.title"] = en["sftp.hostKey.title"]
        #expect(Self.untranslated(en: en, cs: m).contains("sftp.hostKey.title"))
        m = cs; m["sftp.hostKey.title"] = nil
        #expect(Set(en.keys) != Set(m.keys))
    }

    @Test("V16-AC-24 SFTP job titles count through Plural.key and have all three forms; split presets read MiB")
    func sftpAndPresets() throws {
        let en = try Self.table("en"), cs = try Self.table("cs")
        for kind in ["download", "upload", "delete"] { for f in ["one", "few", "many"] { #expect(en["job.sftp.\(kind).\(f)"] != nil && cs["job.sftp.\(kind).\(f)"] != nil) } }
        #expect(try V15AppSourceTests.text("MainWindow+SFTP.swift").contains("Plural.key(\"job.sftp.\\(p.kind.rawValue)\""))
        for t in [en, cs] { #expect(t["split.preset.mb100"] == "100 MiB") }
        #expect(cs["job.sftp.download.few"]!.contains("položky"))
    }
}
