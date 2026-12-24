import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct FinderTagsTests {
    let en = Locale(identifier: "en"), cs = Locale(identifier: "cs_CZ")

    @Test("V12-AC-26 standard names in en and cs, case-insensitive; unknown → nil; colors(of:) unique in Finder order")
    func names() {
        for (n, c) in [("Red", TagColor.red), ("červená", .red), ("ORANGE", .orange), ("Oranžová", .orange), ("Grey", .gray),
                       ("Šedá", .gray), ("Zelená", .green), ("fialova", .purple), ("Modrá", .blue), ("Žlutá", .yellow)] {
            #expect(TagColor(tagName: n) == c, "\(n)")
        }
        #expect(TagColor(tagName: "Work") == nil && TagColor(tagName: "") == nil && TagColor(tagName: "Red!") == nil)
        #expect(FinderTags.colors(of: ["Blue", "Work", "Červená", "Red", "Green"]) == [.green, .blue, .red])
        #expect(TagColor.allCases.map(\.rawValue) == [1, 2, 3, 4, 5, 6, 7])
    }

    @Test("V12-AC-27 each name maps to its Finder label number (yellow 5, red 6)")
    func labelNumbers() {
        for (n, label) in [("Gray", 1), ("Green", 2), ("Purple", 3), ("Blue", 4), ("Yellow", 5), ("Red", 6), ("Orange", 7),
                           ("Šedá", 1), ("Zelená", 2), ("Fialová", 3), ("Modrá", 4), ("Žlutá", 5), ("Červená", 6), ("Oranžová", 7)] {
            #expect(TagColor(tagName: n)?.rawValue == label, "\(n)")
        }
    }

    @Test("V12-AC-27 state is all/some/none across targets")
    func state() {
        #expect(FinderTags.state(of: .red, in: [["Red"], ["Červená", "x"]]) == .all)
        #expect(FinderTags.state(of: .red, in: [["Red"], []]) == .some)
        #expect(FinderTags.state(of: .red, in: [["Blue"], []]) == .none)
        #expect(FinderTags.state(of: .red, in: []) == .none)
    }

    @Test("V12-AC-27 toggling adds the UI-language name unless all have it, then removes every variant; other tags stay")
    func toggling() {
        #expect(FinderTags.toggling(.red, in: [["Work"], []], locale: cs) == [["Work", "Červená"], ["Červená"]])
        #expect(FinderTags.toggling(.red, in: [["Work"]], locale: en) == [["Work", "Red"]])
        // some → add to the rest, keep the existing spelling
        #expect(FinderTags.toggling(.red, in: [["Red"], []], locale: cs) == [["Red"], ["Červená"]])
        // all → remove both spellings, keep others
        #expect(FinderTags.toggling(.red, in: [["Red", "Work"], ["Červená"]], locale: cs) == [["Work"], []])
        #expect(FinderTags.toggling(.blue, in: [["Red", "Blue"]], locale: en) == [["Red"]])
    }
}
