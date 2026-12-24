import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct DisplayTests {
    @Test("M1.5-AC-01 sizes always carry a space and unit")
    func sizes() {
        #expect(Display.size(0) == "0 B"); #expect(Display.size(28) == "28 B"); #expect(Display.size(999) == "999 B")
        #expect(Display.size(1000) == "1.0 KB"); #expect(Display.size(3_700_000) == "3.7 MB")
        #expect(Display.size(999_999) == "1.0 MB"); #expect(Display.size(4_200_000_000) == "4.2 GB")
    }

    @Test("M1.5-AC-02 date is YYYY-MM-DD HH:MM in the given zone")
    func dates() {
        let d = Date(timeIntervalSince1970: 1_798_052_700)   // 2026-12-23 19:05 UTC
        #expect(Display.date(d, in: TimeZone(identifier: "UTC")!) == "2026-12-23 19:05")
        #expect(Display.date(d, in: TimeZone(identifier: "Asia/Tokyo")!) == "2026-12-24 04:05")
    }

    private func entry(_ n: String, _ k: EntryKind, _ size: Int64? = nil) -> Entry {
        Entry(url: URL(fileURLWithPath: "/x/\(n)"), name: n, kind: k, size: size, modified: .distantPast,
              isHidden: false, isPackage: false, mark: .none)
    }

    @Test("M1.5-AC-03 type glyphs")
    func glyphs() {
        #expect(Display.glyph(entry("d", .directory)) == "[/]"); #expect(Display.glyph(entry("f", .file)) == "[.]")
        #expect(Display.glyph(entry("l", .symlink)) == "[@]"); #expect(Display.glyph(entry("..", .directory)) == "[^]")
    }

    @Test("M1.5-AC-04 footer counts skip '..' and sum marked bytes")
    func footer() {
        var s = PaneState(folder: URL(fileURLWithPath: "/x"))
        s.load([entry("a", .file, 1500), entry("b", .file, 500), entry("d", .directory)])
        #expect(s.visibleCount == 3 && s.selectionBytes == 0)
        s.focus("a"); s.toggleMark(advance: true); s.toggleMark(advance: false)
        #expect(s.selection == ["a", "b"] && s.selectionBytes == 2000)
    }
}

@Suite struct LocaleDisplayTests {
    let en = Locale(identifier: "en"), cs = Locale(identifier: "cs_CZ")
    @Test("V12-AC-29 sizes follow the locale; default is English")
    func sizes() {
        #expect(Display.size(776_900_000_000, locale: en) == "776.9 GB"); #expect(Display.size(776_900_000_000, locale: cs) == "776,9 GB")
        #expect(Display.size(999, locale: cs) == "999 B"); #expect(Display.size(999, locale: en) == "999 B")
        #expect(Display.size(3_700_000) == "3.7 MB")
    }
    @Test("V12-AC-29 bare cs (what the app passes) is Czech too")
    func bareCs() {
        let c = Locale(identifier: "cs")
        #expect(Display.isCzech(c) && Display.size(1_500_000, locale: c) == "1,5 MB" && !Display.isCzech(en))
    }
    @Test("V12-AC-30 dates follow the locale")
    func dates() {
        let d = Date(timeIntervalSince1970: 1_798_106_400), utc = TimeZone(identifier: "UTC")!   // 2026-12-24 10:00 UTC
        #expect(Display.date(d, in: utc, locale: en) == "2026-12-24 10:00"); #expect(Display.date(d, in: utc) == "2026-12-24 10:00")
        #expect(Display.date(d, in: TimeZone(identifier: "Europe/Prague")!, locale: cs) == "24. 12. 2026 11:00")
        let j = Date(timeIntervalSince1970: 1_767_657_600)   // 2026-01-06 00:00 UTC
        #expect(Display.date(j, in: utc, locale: cs) == "6. 1. 2026 00:00")
    }
}
