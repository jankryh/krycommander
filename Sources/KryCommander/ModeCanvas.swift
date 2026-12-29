import AppKit
import QuickLookThumbnailing
import KryCommanderCore

/// One row / cell of a canvas mode. Built by the pane from `PaneState.visible` (Brief, Thumbnails) or `TreeState.rows` (Tree).
struct CanvasItem {
    let name: String, url: URL
    var isFolder = false, isPackage = false, marked = false, badge = ""
    var cloud: CloudState = .local
    var tags: [NSColor] = []
    var label: String { name + badge }
    var depth = 0, expanded: Bool?
    /// Colour rule for the name (nil = none); marked items keep the accent colour.
    var tint: NSColor?
}

/// Shared base of the Brief, Tree and Thumbnails views: custom drawn, one flipped view inside the pane's scroll view.
/// It owns no selection state: cursor and marks are read from the pane's model and every gesture goes back to the pane.
@MainActor class ItemCanvas: NSView, NSDraggingSource {
    weak var pane: PaneViewController?
    var items: [CanvasItem] = []
    var cursor: Int?
    /// What the items were built from (`PaneState.revision` plus badge and colour inputs); nil = rebuild at the next render.
    var stamp: Int?
    /// Cursor-only change: redraws the two affected cells instead of every item.
    func moveCursor(to new: Int?) {
        let old = cursor; cursor = new
        for i in [old, new] { if let i, items.indices.contains(i) { setNeedsDisplay(rect(of: i)) } }
        scrollToCursor()
    }
    private var downPoint: NSPoint?
    private var downIndex: Int?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { fatalError() }

    // subclass API
    func contentSize(clip: NSSize) -> NSSize { clip }
    func rect(of i: Int) -> NSRect { .zero }
    func index(at p: NSPoint) -> Int? { nil }
    func visible(in r: NSRect) -> Range<Int> { 0..<items.count }
    func drawItem(_ i: Int, in r: NSRect) {}
    func didScroll() {}
    func isDisclosure(_ i: Int, at p: NSPoint) -> Bool { false }

    func reload() {
        let clip = enclosingScrollView?.contentView.bounds.size ?? bounds.size
        let s = contentSize(clip: clip)
        if frame.size != s { setFrameSize(s) }
        needsDisplay = true; didScroll()
    }
    func scrollToCursor() { if let c = cursor, items.indices.contains(c) { scrollToVisible(rect(of: c)) } }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let clip = superview as? NSClipView else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
    }
    @objc private func scrolled() { needsDisplay = true; didScroll() }

    override func draw(_ dirty: NSRect) {
        Theme.paneBg.setFill(); dirty.fill()
        for i in visible(in: dirty) where items.indices.contains(i) {
            let r = rect(of: i)
            if items[i].marked { Theme.markedTint.setFill(); r.fill() }
            if i == cursor { Theme.drawCursor(in: r, active: pane?.isActive == true) }   // outline over the mark: cursor ≠ selection
            drawItem(i, in: r)
        }
    }

    static func text(_ s: String, in r: NSRect, color: NSColor, font: NSFont = Theme.paneFont, align: NSTextAlignment = .left) {
        let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingMiddle; p.alignment = align
        let h = ceil(font.boundingRectForFont.height)
        (s as NSString).draw(in: NSRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h),
                             withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
    }
    /// The name with the iCloud symbol right after it (Finder style, same in every view); centred names stay centred as a whole.
    static func label(_ it: CanvasItem, in r: NSRect, color: NSColor, font: NSFont = Theme.paneFont, align: NSTextAlignment = .left) {
        guard let img = Cloud.symbol(it.cloud, pointSize: font.pointSize + 1) else { return text(it.label, in: r, color: color, font: font, align: align) }
        let gap: CGFloat = 4, iw = img.size.width
        let tw = min(ceil((it.label as NSString).size(withAttributes: [.font: font]).width) + 1, max(r.width - iw - gap, 10))
        let x = align == .center ? r.midX - (tw + gap + iw) / 2 : r.minX
        text(it.label, in: NSRect(x: x, y: r.minY, width: tw, height: r.height), color: color, font: font)
        img.draw(in: NSRect(x: x + tw + gap, y: r.midY - img.size.height / 2, width: iw, height: img.size.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    static func upArrow(size: CGFloat) -> NSImage {
        NSImage(systemSymbolName: "arrow.up", accessibilityDescription: "..")!
            .withSymbolConfiguration(.init(pointSize: size, weight: .light).applying(.init(paletteColors: [Theme.muted])))!
    }
    func nameColor(_ it: CanvasItem) -> NSColor { it.marked ? Theme.accent : it.tint ?? (it.isFolder ? Theme.accent : Theme.text) }

    // MARK: mouse, keys, menus: decisions are the pane's (same rules as the table)

    override func becomeFirstResponder() -> Bool { pane?.setActive(true); return super.becomeFirstResponder() }
    override func keyDown(with event: NSEvent) {
        if pane?.handleKey(event) != true { pane?.reportUnhandled(event); super.keyDown(with: event) }
    }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil), i = index(at: p)
        downPoint = p; downIndex = i
        pane?.canvasMouseDown(event, index: i, disclosure: i.map { isDisclosure($0, at: p) } ?? false)
    }
    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let d = downPoint, let i = downIndex, hypot(p.x - d.x, p.y - d.y) > 4, let urls = pane?.dragURLs(index: i), !urls.isEmpty else { return }
        downPoint = nil
        let dragItems = urls.map { u -> NSDraggingItem in
            let it = NSDraggingItem(pasteboardWriter: u as NSURL)
            let r = rect(of: i)
            it.setDraggingFrame(r, contents: NSWorkspace.shared.icon(forFile: u.path)); return it
        }
        beginDraggingSession(with: dragItems, event: event, source: self)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        pane?.contextMenu(forRow: index(at: convert(event.locationInWindow, from: nil)) ?? -1)
    }
    override func otherMouseDown(with event: NSEvent) {
        switch event.buttonNumber { case 3: pane?.goBack(); case 4: pane?.goForward(); default: super.otherMouseDown(with: event) }
    }

    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { [.copy, .move] }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { RightDrag.active = false; pane?.reload(); pane?.host?.dragEnded() }
    override func rightMouseDown(with e: NSEvent) {
        guard let i = index(at: convert(e.locationInWindow, from: nil)), pane?.isTree == false,
              RightDrag.track(e, in: self, urls: { pane?.dragURLs(index: i) ?? [] }, frame: rect(of: i)) else { return super.rightMouseDown(with: e) }
    }
    override func draggingEntered(_ info: any NSDraggingInfo) -> NSDragOperation {
        if let p = pane { p.host?.dragOver(p, info) }
        return info.draggingSourceOperationMask.contains(.copy) || info.draggingSourceOperationMask.contains(.move) ? .copy : []
    }
    override func draggingUpdated(_ info: any NSDraggingInfo) -> NSDragOperation { draggingEntered(info) }
    override func draggingExited(_ info: (any NSDraggingInfo)?) { pane?.host?.dragEnded() }
    override func performDragOperation(_ info: any NSDraggingInfo) -> Bool { pane?.performDrop(info) ?? false }
}

/// Brief: names only, flowing down then across; horizontal scroll. Math in Core (`BriefLayout`).
@MainActor final class BriefCanvas: ItemCanvas {
    private(set) var layout = BriefLayout.layout(count: 0, paneWidth: 0, paneHeight: 0, rowHeight: 1, minColumnWidth: 1)
    private var rowH: CGFloat { Theme.rowHeight }

    override func contentSize(clip: NSSize) -> NSSize {
        // Column width from the longest visible name (by character count, measured once) plus padding.
        let longest = items.max { $0.name.count < $1.name.count }?.name ?? ""
        let w = ceil((longest as NSString).size(withAttributes: [.font: Theme.paneFont]).width) + 24
        layout = BriefLayout.layout(count: items.count, paneWidth: clip.width, paneHeight: clip.height, rowHeight: rowH, minColumnWidth: w)
        return NSSize(width: max(clip.width, layout.columnWidth * CGFloat(layout.columns)), height: clip.height)
    }
    override func rect(of i: Int) -> NSRect {
        guard let p = layout.position(of: i) else { return .zero }
        return NSRect(x: CGFloat(p.column) * layout.columnWidth, y: CGFloat(p.row) * rowH, width: layout.columnWidth, height: rowH)
    }
    override func index(at p: NSPoint) -> Int? {
        layout.index(column: Int(max(p.x, 0) / layout.columnWidth), row: Int(max(p.y, 0) / rowH))
    }
    override func visible(in r: NSRect) -> Range<Int> {
        let a = Int(max(r.minX, 0) / layout.columnWidth) * layout.rowsPerColumn
        let b = (Int(max(r.maxX, 0) / layout.columnWidth) + 1) * layout.rowsPerColumn
        return min(a, items.count)..<min(b, items.count)
    }
    override func drawItem(_ i: Int, in r: NSRect) {
        let it = items[i]
        Self.label(it, in: r.insetBy(dx: 6, dy: 0), color: nameColor(it))
    }
}

/// Tree: folders only; indentation and a disclosure triangle per row. Rows come from Core's `TreeState`.
@MainActor final class TreeCanvas: ItemCanvas {
    private var rowH: CGFloat { Theme.rowHeight }
    private static let indent: CGFloat = 16
    override func contentSize(clip: NSSize) -> NSSize { NSSize(width: clip.width, height: max(clip.height, CGFloat(items.count) * rowH)) }
    override func rect(of i: Int) -> NSRect { NSRect(x: 0, y: CGFloat(i) * rowH, width: bounds.width, height: rowH) }
    override func index(at p: NSPoint) -> Int? { let i = Int(max(p.y, 0) / rowH); return items.indices.contains(i) ? i : nil }
    override func visible(in r: NSRect) -> Range<Int> {
        min(Int(max(r.minY, 0) / rowH), items.count)..<min(Int(max(r.maxY, 0) / rowH) + 1, items.count)
    }
    override func isDisclosure(_ i: Int, at p: NSPoint) -> Bool {
        let x = 6 + CGFloat(items[i].depth) * Self.indent
        return p.x >= x - 2 && p.x <= x + 14
    }
    override func drawItem(_ i: Int, in r: NSRect) {
        let it = items[i], x = r.minX + 6 + CGFloat(it.depth) * Self.indent
        if it.expanded != nil { Self.text(it.expanded == true ? "▾" : "▸", in: NSRect(x: x - 2, y: r.minY, width: 16, height: r.height), color: Theme.text, font: NSFont.systemFont(ofSize: 15, weight: .bold)) }
        Self.text(it.name, in: NSRect(x: x + 16, y: r.minY, width: max(r.maxX - x - 22, 10), height: r.height), color: nameColor(it))
    }
}

/// Thumbnails: grid of cells. Only the visible range (plus a row of margin) asks `QLThumbnailGenerator`; cells that scroll
/// away are cancelled. Which items may ask is Core's `ThumbnailPolicy`; the rest keep the system icon.
@MainActor final class ThumbCanvas: ItemCanvas {
    var cell: CGFloat = CGFloat(ThumbnailSize.default) { didSet { if cell != oldValue { cancelAll(); reload() } } }
    var onNetwork = false
    var folder: URL?
    private static let spacing = 24.0, margin: CGFloat = 12
    private var images: [String: NSImage] = [:]
    private var cloudStates: [String: CloudState] = [:], cloudReading: Set<String> = []   // per reload, never read on main
    private var requests = ThumbnailRequests()
    private var running: [Int: (QLThumbnailGenerator.Request, Task<Void, Never>)] = [:]
    private var grid: GridLayout { GridLayout(width: Double(bounds.width - 2 * Self.margin), cell: Double(cell), spacing: Self.spacing, count: items.count) }

    override func contentSize(clip: NSSize) -> NSSize {
        let g = GridLayout(width: Double(clip.width - 2 * Self.margin), cell: Double(cell), spacing: Self.spacing, count: items.count)
        let rows = (items.count + g.columns - 1) / g.columns
        return NSSize(width: clip.width, height: max(clip.height, CGFloat(rows) * CGFloat(g.rowHeight) + 2 * Self.margin))
    }
    override func rect(of i: Int) -> NSRect {
        let g = grid, c = i % g.columns, r = i / g.columns, step = cell + CGFloat(Self.spacing)
        return NSRect(x: Self.margin + CGFloat(c) * step, y: Self.margin + CGFloat(r) * step, width: cell, height: cell + CGFloat(Self.spacing))
    }
    override func index(at p: NSPoint) -> Int? {
        let g = grid, step = cell + CGFloat(Self.spacing)
        let c = Int((p.x - Self.margin) / step), r = Int((p.y - Self.margin) / step)
        guard p.x >= Self.margin, p.y >= Self.margin, c < g.columns else { return nil }
        let i = r * g.columns + c
        return items.indices.contains(i) && rect(of: i).contains(p) ? i : nil
    }
    var columns: Int { grid.columns }
    private func range(for r: NSRect) -> Range<Int> { grid.visibleRange(offset: Double(r.minY - Self.margin), viewportHeight: Double(r.height)) }
    override func visible(in r: NSRect) -> Range<Int> { range(for: r) }

    override func drawItem(_ i: Int, in r: NSRect) {
        let it = items[i], tile = NSRect(x: r.minX, y: r.minY, width: cell, height: cell), box = tile.insetBy(dx: 4, dy: 4)
        // One rule for every tile: a square tile, the image aspect-fitted inside it (never cropped).
        Theme.muted.withAlphaComponent(0.08).setFill(); NSBezierPath(roundedRect: tile, xRadius: Theme.radius, yRadius: Theme.radius).fill()
        let up = it.name == PaneState.parentRowName   // ".." is "go up", not a folder named ".."
        let img = up ? Self.upArrow(size: cell * 0.36) : images[it.url.path] ?? NSWorkspace.shared.icon(forFile: it.url.path)
        let s = img.size, k = up ? 1 : min(box.width / max(s.width, 1), box.height / max(s.height, 1))
        let d = NSSize(width: s.width * k, height: s.height * k)
        img.draw(in: NSRect(x: box.midX - d.width / 2, y: box.midY - d.height / 2, width: d.width, height: d.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        if it.marked, let c = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .semibold).applying(.init(paletteColors: [.white, Theme.accent]))) {
            c.draw(in: NSRect(x: tile.minX + 6, y: tile.minY + 6, width: c.size.width, height: c.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        for (n, color) in it.tags.prefix(3).enumerated() {   // Finder tags as 6 pt dots under the image, like the list view
            color.setFill(); NSBezierPath(ovalIn: NSRect(x: tile.midX - CGFloat(min(it.tags.count, 3)) * 5 + CGFloat(n) * 10 + 2, y: tile.maxY - 10, width: 6, height: 6)).fill()
        }
        Self.label(it, in: NSRect(x: r.minX, y: r.minY + cell, width: cell, height: CGFloat(Self.spacing)), color: nameColor(it),
                  font: NSFont.systemFont(ofSize: 11), align: .center)
    }

    // MARK: visible cells only (request bookkeeping in Core: ThumbnailRequests)

    override func didScroll() {
        guard window != nil else { return }
        let r = range(for: visibleRect)
        let plan = requests.update(visible: r, eligible: { [self] in canRequest($0) }, have: { [self] in images[items[$0].url.path] != nil })
        for i in plan.cancel { cancel(i) }
        for i in plan.start { start(i) }
    }
    private func canRequest(_ i: Int) -> Bool {
        guard items.indices.contains(i), pane?.zip == nil else { return false }
        let it = items[i]
        // resource values are read off the main thread and cached until the next reload; until then the tile is not requested
        guard let cloud = cloudStates[it.url.path] else { readCloud(it.url); return false }
        return ThumbnailPolicy.shouldRequest(ThumbnailCandidate(isFolder: it.isFolder, isPackage: it.isPackage,
            cloud: cloud, onNetworkVolume: onNetwork))
    }
    private func readCloud(_ url: URL) {
        guard !cloudReading.contains(url.path) else { return }
        cloudReading.insert(url.path)
        Task { [weak self] in
            let s = await Task.detached { Cloud.state(url) }.value
            guard let self else { return }
            self.cloudReading.remove(url.path); self.cloudStates[url.path] = s; self.didScroll()
        }
    }
    private func start(_ i: Int) {
        let url = items[i].url, scale = window?.backingScaleFactor ?? 2
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: cell, height: cell), scale: scale, representationTypes: .thumbnail)
        running[i] = (req, Task { [weak self] in
            let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req)
            guard !Task.isCancelled, let self else { return }
            self.running[i] = nil; self.requests.finish(i)
            if let cg = rep?.cgImage {
                if self.images.count > 3000 { self.images = [:] }
                self.images[url.path] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                self.setNeedsDisplay(self.rect(of: i))
            }
        })
    }
    private func cancel(_ i: Int) {
        guard let (req, task) = running.removeValue(forKey: i) else { return }
        task.cancel(); QLThumbnailGenerator.shared.cancel(req)
    }
    /// Items changed or the mode was left: drop every request (the cache of finished images stays).
    func cancelAll() { for i in requests.cancelAll() { cancel(i) } }
    override func reload() { cancelAll(); cloudStates = [:]; super.reload() }
}
