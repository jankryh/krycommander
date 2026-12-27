import AppKit
import KryCommanderCore

/// The only place with colors and fonts ("terminal-inspired commander": dark, flat, dense, one accent).
/// Colors are dynamic: they follow the system appearance (light/dark switch UI is M2-AC-19).
@MainActor enum Theme {
    private static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a)
    }
    static func dyn(dark: UInt32, light: UInt32) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? hex(dark) : hex(light) }
    }

    static let appBg = dyn(dark: 0x141414, light: 0xF5F5F5)
    static let paneBg = dyn(dark: 0x181818, light: 0xFFFFFF)
    static let stripe = dyn(dark: 0x1E1E1E, light: 0xF7F7F7)
    static let headerBg = dyn(dark: 0x1A1A1A, light: 0xEDEDED)
    static let border = dyn(dark: 0x2E2E2E, light: 0xE5E5E5)
    static let controlBorder = dyn(dark: 0x3A3A3A, light: 0xC4C4C4)
    static let text = dyn(dark: 0xE8E8E8, light: 0x1A1A1A)
    static let secondary = dyn(dark: 0xBDBDBD, light: 0x444444)
    static let muted = dyn(dark: 0x8E8E8E, light: 0x6B6B6B)       // 5.4:1 on paneBg (WCAG AA 4.5:1)
    static let disabled = dyn(dark: 0x6A6A6A, light: 0x9A9A9A)
    /// Accent choice (M2-AC-19); `applyAccent` swaps it, panes redraw.
    static var accent = orange
    /// Light mode gets a darker orange: #FF9F0A is only 2.1:1 on white, #B85400 is 4.9:1.
    static let orange = dyn(dark: 0xFF9F0A, light: 0xB85400)
    static func accentColor(_ a: AccentChoice) -> NSColor {
        switch a {
        case .system: NSColor.controlAccentColor
        case .blue: hex(0x3B9EFF)
        case .green: hex(0x34C759)
        case .orange: orange
        case .purple: hex(0xBF5AF2)
        }
    }
    static func applyAccent(_ a: AccentChoice) {
        accent = accentColor(a)
        markedTint = accent.withAlphaComponent(0.12)
    }
    static var markedTint = accent.withAlphaComponent(0.12)

    /// Data (names, sizes, dates, labels, shortcut hints).
    /// UI zoom (M2-AC-25) scales the pane data font and the row height.
    static var zoom = 1.0
    static var paneFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static func applyZoom(_ z: ZoomLevel) {
        zoom = z.scale
        paneFont = NSFont.monospacedSystemFont(ofSize: 12 * z.scale, weight: .regular)
        rowHeight = (22 * z.scale).rounded()
    }
    static let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let monoBold = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    /// Actions / buttons.
    static let ui = NSFont.systemFont(ofSize: 12)
    static var rowHeight: CGFloat = 22
    /// Column width for `chars` mono characters plus a 2ch gutter (cell text adds its own 6 pt padding).
    static func columnWidth(_ chars: Int) -> CGFloat {
        ceil(CGFloat(chars + 2) * ("0" as NSString).size(withAttributes: [.font: paneFont]).width)
    }
    static let radius: CGFloat = 3
    static func drawCursor(in r: NSRect, active: Bool) {
        let p = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius)
        (active ? accent.withAlphaComponent(0.06) : muted.withAlphaComponent(0.06)).setFill(); p.fill()
        (active ? accent : muted.withAlphaComponent(0.6)).setStroke(); p.lineWidth = active ? 1.5 : 1; p.stroke()
    }
}

/// Flat rectangle: optional fill and 1 px lines (colors resolve at draw time, so appearance changes just work).
final class BoxView: NSView {
    var fill: NSColor? { didSet { needsDisplay = true } }
    var line: NSColor = Theme.border
    var edges: NSRectEdge.Set = [] { didSet { needsDisplay = true } }
    var radius: CGFloat = 0   // > 0: rounded outline on all sides instead of the edge lines
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        if radius > 0 {
            let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            if let fill { fill.setFill(); p.fill() }
            line.setStroke(); p.lineWidth = 1; p.stroke(); return
        }
        if let fill { fill.setFill(); bounds.fill() }
        line.setFill()
        if edges.contains(.top) { NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() }
        if edges.contains(.bottom) { NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill() }
        if edges.contains(.left) { NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill() }
        if edges.contains(.right) { NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill() }
    }
}

extension BoxView {
    /// Search-field look for the pane filter: 6 pt rounded outline and a magnifier at the leading edge.
    func searchStyle() {
        radius = 6
        let lens = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 12, weight: .regular))!)
        lens.contentTintColor = Theme.muted; lens.frame = NSRect(x: 7, y: 5, width: 14, height: 14); addSubview(lens)
    }
}

extension NSRectEdge { struct Set: OptionSet { let rawValue: Int
    static let top = Set(rawValue: 1), bottom = Set(rawValue: 2), left = Set(rawValue: 4), right = Set(rawValue: 8) } }

/// Flat label helper (mono data text by default).
@MainActor func themedLabel(_ s: String = "", font: NSFont = Theme.mono, color: NSColor = Theme.text) -> NSTextField {
    let t = NSTextField(labelWithString: s)
    t.font = font; t.textColor = color; t.lineBreakMode = .byTruncatingTail
    t.maximumNumberOfLines = 1; t.usesSingleLineMode = true; t.cell?.wraps = false   // long names truncate, never wrap into the next row
    t.translatesAutoresizingMaskIntoConstraints = false
    return t
}

/// Row: stripe, marked tint, cursor outline (2 px accent in the active pane, 1 px grey otherwise).
final class ThemedRowView: NSTableRowView {
    var index = 0 { didSet { needsDisplay = true } }
    var marked = false { didSet { needsDisplay = true } }
    var paneActive = false { didSet { needsDisplay = true } }
    override var isSelected: Bool { didSet { needsDisplay = true } }   // the table's single selection is the cursor
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }   // keep our text colors on the cursor row
    override func drawBackground(in dirtyRect: NSRect) {
        (index % 2 == 0 ? Theme.paneBg : Theme.stripe).setFill(); bounds.fill()
        if marked { Theme.markedTint.setFill(); bounds.fill() }
        guard let t = superview as? NSTableView, t.numberOfColumns > 2 else { return }   // faint column lines, rows only (skip glyph column and last edge)
        Theme.border.withAlphaComponent(0.5).setFill()
        for i in 1..<(t.numberOfColumns - 1) { NSRect(x: t.rect(ofColumn: i).maxX - 1, y: 0, width: 1, height: bounds.height).fill() }
        if isSelected { Theme.drawCursor(in: bounds, active: paneActive) }
    }
    /// The cursor is an outline, so it never reads as a selection (marked rows carry the tint): 1.5 pt accent in the
    /// active pane, 1 pt grey otherwise.
    override func drawSelection(in dirtyRect: NSRect) {}   // the cursor is drawn in drawBackground: also when the window is not key
}

final class ThemedHeaderCell: NSTableHeaderCell {
    override func draw(withFrame f: NSRect, in v: NSView) {
        Theme.headerBg.setFill(); f.fill()
        Theme.border.setFill(); NSRect(x: f.minX, y: f.maxY - 1, width: f.width, height: 1).fill()
        NSRect(x: f.maxX - 1, y: f.minY + 4, width: 1, height: f.height - 8).fill()   // column boundary, also the resize grip
        drawInterior(withFrame: f.insetBy(dx: 4, dy: 0), in: v)
    }
    func set(title: String, right: Bool) {
        let p = NSMutableParagraphStyle(); p.alignment = right ? .right : .left
        attributedStringValue = NSAttributedString(string: title, attributes: [
            .font: Theme.mono, .foregroundColor: Theme.muted, .paragraphStyle: p])
    }
}

/// Flat action button: `shortcut label`, centered; no outlines, a fill only on hover and press.
final class ActionButton: NSButton {
    var hint = ""
    private var hover = false { didSet { needsDisplay = true } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hover = true }
    override func mouseExited(with e: NSEvent) { hover = false }
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.radius, yRadius: Theme.radius)
        if isHighlighted { Theme.markedTint.setFill(); p.fill() } else if hover { Theme.text.withAlphaComponent(0.06).setFill(); p.fill() }
        let hintAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: Theme.muted]
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        let labelAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: Theme.text, .paragraphStyle: para]
        let hs = (hint as NSString).size(withAttributes: hintAttrs), chipW = ceil(hs.width), chipH: CGFloat = 18, gap: CGFloat = 6
        let ls = (title as NSString).size(withAttributes: labelAttrs)
        let labelW = min(ceil(ls.width), max(0, bounds.width - chipW - gap - 8))
        var x = ((bounds.width - (chipW + gap + labelW)) / 2).rounded(.down)
        let chip = NSRect(x: x + 0.5, y: ((bounds.height - chipH) / 2).rounded() + 0.5, width: chipW - 1, height: chipH - 1)
        (hint as NSString).draw(at: NSPoint(x: x, y: chip.midY - hs.height / 2), withAttributes: hintAttrs)
        x += chipW + gap
        (title as NSString).draw(in: NSRect(x: x, y: (bounds.height - ls.height) / 2, width: labelW, height: ls.height), withAttributes: labelAttrs)
    }
}

/// Mono breadcrumbs `/ Users / x` built from Core's `Breadcrumbs`; every part is clickable.
@MainActor final class CrumbBar: NSView {
    var onPick: ((URL) -> Void)?
    private let stack = NSStackView()
    private var shown: URL?
    private var urls: [URL] = []
    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.spacing = 0; stack.translatesAutoresizingMaskIntoConstraints = false; addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                                     stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
                                     heightAnchor.constraint(equalToConstant: 16)])
        wantsLayer = true; layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    func show(_ folder: URL) {
        guard folder != shown else { return }
        shown = folder; urls = []
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        let crumbs = Breadcrumbs.components(for: folder)
        for (i, c) in crumbs.enumerated() {
            // The root crumb is "/" itself: no separator after it (`/Users / x`, not `/ / Users / x`).
            if i > 0, !(i == 1 && crumbs[0].name == "/") { stack.addArrangedSubview(themedLabel(" / ", color: Theme.muted)) }
            let b = NSButton(title: c.name, target: self, action: #selector(pick(_:)))
            b.isBordered = false; b.tag = urls.count; b.focusRingType = .none; b.refusesFirstResponder = true
            b.attributedTitle = NSAttributedString(string: c.name, attributes: [
                .font: Theme.mono, .foregroundColor: i == crumbs.count - 1 ? Theme.text : Theme.muted])
            urls.append(c.url); stack.addArrangedSubview(b)
        }
    }
    @objc private func pick(_ b: NSButton) { onPick?(urls[b.tag]) }
}

extension Theme {
    /// Syntax token colors (tokenizer is Core; only the mapping lives here). Dynamic: dark / light.
    static func syntax(_ k: TokenKind) -> NSColor {
        switch k {
        case .keyword: dyn(dark: 0xFF7AB2, light: 0xAD3DA4)
        case .string: dyn(dark: 0xFC6A5D, light: 0xC41A16)
        case .comment: dyn(dark: 0x7F8C98, light: 0x5D6C79)
        case .number: dyn(dark: 0xD9C97C, light: 0x1C00CF)
        }
    }
}

import SwiftUI

extension View {
    /// SwiftUI controls (segmented pickers, default buttons, toggles) in the app accent instead of the system blue.
    @MainActor func appTint() -> some View { tint(Color(nsColor: Theme.accent)) }
}

/// Menu target for the Shift-drop choice (menu items need an object target).
@MainActor final class DropChoice: NSObject {
    static let shared = DropChoice()
    @objc func pick(_ i: NSMenuItem) { (i.representedObject as? () -> Void)?() }
}
