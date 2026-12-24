import Foundation

/// The 7 Finder label colours (label numbers 1…7 in Finder order).
public enum TagColor: Int, Sendable, CaseIterable {
    case gray = 1, green, purple, blue, yellow, red, orange

    private static let names: [TagColor: (en: String, cs: String)] = [
        .gray: ("Gray", "Šedá"), .green: ("Green", "Zelená"), .purple: ("Purple", "Fialová"), .blue: ("Blue", "Modrá"),
        .yellow: ("Yellow", "Žlutá"), .red: ("Red", "Červená"), .orange: ("Orange", "Oranžová")]
    /// Extra spellings Finder uses (`Grey`) or Czech systems may show (`Šedivá`).
    private static let aliases: [String: TagColor] = ["grey": .gray, "sediva": .gray]

    /// Standard English or Czech name, case- and diacritic-insensitive. Anything else → nil.
    public init?(tagName: String) {
        let n = FileInfo.fold(tagName.trimmingCharacters(in: .whitespaces))
        if let c = Self.aliases[n] { self = c; return }
        guard let c = Self.names.first(where: { FileInfo.fold($0.value.en) == n || FileInfo.fold($0.value.cs) == n })?.key else { return nil }
        self = c
    }

    /// Name written to a file for a UI language (`cs…` = Czech, otherwise English).
    public func name(locale: Locale) -> String {
        let n = Self.names[self]!
        return Display.isCzech(locale) ? n.cs : n.en
    }

    /// Every spelling that means this colour (removed together).
    var variants: [String] { [Self.names[self]!.en, Self.names[self]!.cs] + Self.aliases.filter { $0.value == self }.map(\.key) }
}

public enum TagState: Sendable, Equatable { case all, some, none }

public enum FinderTags {
    /// Unique colours of a file's tag names, in Finder order.
    public static func colors(of tags: [String]) -> [TagColor] {
        let set = Set(tags.compactMap { TagColor(tagName: $0) })
        return TagColor.allCases.filter(set.contains)
    }

    /// `.all` when every target carries the colour, `.some` when at least one does.
    public static func state(of color: TagColor, in targets: [[String]]) -> TagState {
        let has = targets.map { colors(of: $0).contains(color) }
        if !has.isEmpty && has.allSatisfy({ $0 }) { return .all }
        return has.contains(true) ? .some : .none
    }

    /// New tag names per target after choosing `color`: added (in the UI language) to every target unless all
    /// already have it, then removed in every spelling. Tags of other kinds are never touched.
    public static func toggling(_ color: TagColor, in targets: [[String]], locale: Locale) -> [[String]] {
        if state(of: color, in: targets) == .all {
            return targets.map { $0.filter { TagColor(tagName: $0) != color } }
        }
        return targets.map { tags in
            colors(of: tags).contains(color) ? tags : tags + [color.name(locale: locale)]
        }
    }
}
