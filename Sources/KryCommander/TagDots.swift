import AppKit
import KryCommanderCore

/// Finder tags: colour dots after the name and the Tags ▸ submenu. Colour logic is Core's `FinderTags`/`TagColor`.
extension TagColor {
    var nsColor: NSColor {
        switch self {
        case .gray: .systemGray; case .green: .systemGreen; case .purple: .systemPurple; case .blue: .systemBlue
        case .yellow: .systemYellow; case .red: .systemRed; case .orange: .systemOrange
        }
    }
}

@MainActor enum TagStore {
    static func names(_ url: URL) -> [String] { (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? [] }

    /// At most 3 coloured dots, then "+" (V12-AC-28).
    static func colors(for url: URL) -> [NSColor] { FinderTags.colors(of: names(url)).map(\.nsColor) }
    static func dots(for url: URL, font: NSFont) -> NSAttributedString {
        let colors = FinderTags.colors(of: names(url))
        let out = NSMutableAttributedString()
        for c in colors.prefix(3) { out.append(NSAttributedString(string: " ●", attributes: [.font: font, .foregroundColor: c.nsColor])) }
        if colors.count > 3 { out.append(NSAttributedString(string: "+", attributes: [.font: font, .foregroundColor: Theme.muted])) }
        return out
    }

    /// Applies the new names; returns the first error (read-only volume, …) so the caller can alert.
    static func apply(_ color: TagColor, to urls: [URL]) -> Error? {
        let next = FinderTags.toggling(color, in: urls.map(names), locale: uiLocale)
        for (u, tags) in zip(urls, next) {
            do { var v = URLResourceValues(); v.tagNames = tags; var url = u; try url.setResourceValues(v) } catch { return error }
        }
        return nil
    }
}

extension PaneViewController {
    func tagsMenu(for urls: [URL]) -> NSMenu {
        let m = NSMenu(), all = urls.map(TagStore.names)
        for c in TagColor.allCases {
            let i = NSMenuItem(title: c.name(locale: uiLocale), action: #selector(tagPicked(_:)), keyEquivalent: ""); i.target = self
            i.representedObject = [c.rawValue, urls] as [Any]
            let dot = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in c.nsColor.setFill(); NSBezierPath(ovalIn: r).fill(); return true }
            i.image = dot
            switch FinderTags.state(of: c, in: all) { case .all: i.state = .on; case .some: i.state = .mixed; case .none: break }
            m.addItem(i)
        }
        return m
    }

    @objc func tagPicked(_ i: NSMenuItem) {
        guard let a = i.representedObject as? [Any], let raw = a[0] as? Int, let c = TagColor(rawValue: raw), let urls = a[1] as? [URL] else { return }
        if let e = TagStore.apply(c, to: urls) { onError?(.io(path: urls[0].path, message: e.localizedDescription)) }
        reload()
    }
}
