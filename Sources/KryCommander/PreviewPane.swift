import AppKit
import PDFKit
import KryCommanderCore

/// What a background load produced. All parsing/decoding decisions are Core (PreviewKind, TextDecoding, JSONFormatter, CSVParser, SyntaxTokenizer).
enum PreviewPayload: Sendable {
    case text(String, [SyntaxToken], notice: String?, canWrap: Bool)
    case markdown(String, notice: String?)
    case csv(CSVTable)
    case image(URL), pdf(URL)
    case message(String)
    /// Binary or unknown file: the hex viewer reads it page by page (size in bytes); an iCloud placeholder is never opened.
    case hex(URL, Int64, local: Bool)

    /// Size and local/network decision for the hex viewer: file-system calls, so off the main thread only.
    static func hexInfo(_ url: URL) -> PreviewPayload {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .volumeIsLocalKey])
        return .hex(url, v?.fileSize.map(Int64.init) ?? 0, local: v?.volumeIsLocal ?? false)
    }

    /// Reads at most 2 MiB (+1 to detect truncation). Runs off the main thread.
    static func load(_ url: URL) -> PreviewPayload {
        if SearchSheet.isPlaceholder(url) { return .message(L("hex.notDownloaded")) }
        guard let h = try? FileHandle(forReadingFrom: url) else { return .message(L("error.permissionDenied", url.path)) }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: TextDecoding.previewLimit + 1)) ?? Data()
        let kind = PreviewKind.detect(url: url, head: data)
        switch kind {
        case .image: return .image(url)
        case .pdf: return .pdf(url)
        case .binary, .unsupported: return hexInfo(url)
        default: break
        }
        guard case .text(let d) = TextDecoding.decode(data) else { return .message(L("preview.undecodable")) }
        let cut = d.truncated ? L("preview.truncated") : nil
        switch kind {
        case .markdown: return .markdown(d.text, notice: cut)
        case .csv:
            let t = CSVParser.parse(d.text)
            return .csv(t)
        case .json:
            if case .pretty(let p) = JSONFormatter.pretty(d.text), !d.truncated {
                return .text(p, SyntaxTokenizer.tokenize(p, language: "json"), notice: nil, canWrap: true)
            }
            let note = d.truncated ? cut : { if case .invalid(let o) = JSONFormatter.pretty(d.text) { L("preview.json.invalid", o) } else { nil } }()
            return .text(d.text, SyntaxTokenizer.tokenize(d.text, language: "json"), notice: note, canWrap: true)
        case .code(let lang): return .text(d.text, SyntaxTokenizer.tokenize(d.text, language: lang), notice: cut, canWrap: true)
        default: return .text(d.text, [], notice: cut, canWrap: true)
        }
    }
}

/// Preview in place of the inactive pane (M3-AC-06). Follows the cursor via `show(_:)`.
@MainActor final class PreviewPane: NSView {
    private let header = BoxView()
    private let title = themedLabel(color: Theme.secondary)
    private let notice = themedLabel(font: Theme.ui, color: Theme.muted)
    private let mode = NSSegmentedControl(labels: [L("preview.markdown.rendered"), L("preview.markdown.source")], trackingMode: .selectOne, target: nil, action: nil)
    private let textHex = NSSegmentedControl(labels: [L("hex.text"), L("hex.hex")], trackingMode: .selectOne, target: nil, action: nil)
    private var hexMode = false
    private let wrapBox = NSButton(checkboxWithTitle: L("preview.wrap"), target: nil, action: nil)
    private let copyAll = NSButton(title: L("preview.copyAll"), target: nil, action: nil)
    private let body = NSView()
    private var generation = 0
    private var payload: PreviewPayload?
    private var current: NSView?
    private var wrap = true
    private var csvKeep: AnyObject?
    private(set) var url: URL?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        header.fill = Theme.headerBg; header.edges = [.bottom]
        mode.selectedSegment = 0; mode.target = self; mode.action = #selector(relayout)
        mode.selectedSegmentBezelColor = Theme.accent
        wrapBox.state = .on; wrapBox.target = self; wrapBox.action = #selector(toggleWrap)
        copyAll.target = self; copyAll.action = #selector(copyAllText)
        for b in [wrapBox, copyAll] { b.font = Theme.ui; b.refusesFirstResponder = true }
        mode.refusesFirstResponder = true
        textHex.selectedSegment = 0; textHex.target = self; textHex.action = #selector(switchHex); textHex.refusesFirstResponder = true
        textHex.selectedSegmentBezelColor = Theme.accent
        let controls = NSStackView(views: [textHex, mode, wrapBox, copyAll, notice]); controls.spacing = 10
        for v in [header, body, title, controls] { v.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(header); addSubview(body); header.addSubview(title); header.addSubview(controls)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor), header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor), header.heightAnchor.constraint(equalToConstant: 52),
            title.topAnchor.constraint(equalTo: header.topAnchor, constant: 5), title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10),
            title.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -10),
            controls.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -5), controls.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10),
            body.topAnchor.constraint(equalTo: header.bottomAnchor), body.leadingAnchor.constraint(equalTo: leadingAnchor),
            body.trailingAnchor.constraint(equalTo: trailingAnchor), body.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) { Theme.paneBg.setFill(); bounds.fill() }

    /// Called on every cursor move; the latest call wins (generation guard).
    func show(_ target: URL?) {
        guard target != url else { return }
        url = target; generation += 1
        let g = generation
        guard let target else { apply(.message(L("preview.empty"))); return }
        title.stringValue = target.lastPathComponent
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue { apply(.message(L("preview.unsupported"))); return }
        Task.detached {
            let p = PreviewPayload.load(target)
            await MainActor.run { if self.generation == g { self.apply(p) } }
        }
    }

    private func apply(_ p: PreviewPayload) {
        payload = p
        mode.isHidden = true; wrapBox.isHidden = true; copyAll.isHidden = true; notice.stringValue = ""
        if case .hex = p { textHex.isHidden = true } else if case .message = p { textHex.isHidden = true } else if case .image = p { textHex.isHidden = true } else if case .pdf = p { textHex.isHidden = true } else { textHex.isHidden = false }
        textHex.selectedSegment = hexMode ? 1 : 0
        switch p {
        case .markdown(_, let n): mode.isHidden = false; copyAll.isHidden = false; notice.stringValue = n ?? ""
        case .text(_, _, let n, _): wrapBox.isHidden = false; copyAll.isHidden = false; notice.stringValue = n ?? ""
        case .csv(let t): notice.stringValue = t.truncated ? L("preview.csv.truncated") : ""
        default: break
        }
        relayout()
    }

    @objc private func switchHex() { hexMode = textHex.selectedSegment == 1; relayout() }
    @objc private func toggleWrap() { wrap = wrapBox.state == .on; relayout() }
    @objc private func copyAllText() {
        let s: String
        switch payload { case .text(let t, _, _, _), .markdown(let t, _): s = t; default: return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
    }

    @objc private func relayout() {
        current?.removeFromSuperview(); current = nil
        guard let payload else { return }
        if hexMode, !textHex.isHidden, let u = url {
            let g = generation      // size and volume kind come off the main thread (AC-58)
            Task.detached {
                let p = PreviewPayload.hexInfo(u)
                await MainActor.run { if self.generation == g, self.hexMode { self.render(p) } }
            }
            return
        }
        render(payload)
    }

    private func render(_ payload: PreviewPayload) {
        current?.removeFromSuperview(); current = nil
        let v: NSView
        switch payload {
        case .text(let t, let tokens, _, _): v = Self.textScroll(Self.highlighted(t, tokens), wrap: wrap, numbers: true)
        case .markdown(let t, _):
            v = mode.selectedSegment == 0 ? Self.textScroll(Self.renderMarkdown(t), wrap: true, numbers: false)
                                          : Self.textScroll(Self.highlighted(t, []), wrap: wrap, numbers: true)
        case .csv(let t): v = CSVTableView.make(t) { csvKeep = $0 }
        case .image(let u):
            let iv = NSImageView(image: NSImage(contentsOf: u) ?? NSImage()); iv.imageScaling = .scaleProportionallyUpOrDown; v = iv
        case .pdf(let u): v = PDFBox(url: u)
        case .hex(let u, let size, let local): v = HexView(url: u, size: size, local: local)
        case .message(let m):
            let l = themedLabel(m, color: Theme.muted); l.alignment = .center
            let box = NSView(); box.addSubview(l)
            NSLayoutConstraint.activate([l.centerXAnchor.constraint(equalTo: box.centerXAnchor), l.centerYAnchor.constraint(equalTo: box.centerYAnchor)])
            v = box
        }
        v.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: body.topAnchor), v.bottomAnchor.constraint(equalTo: body.bottomAnchor),
                                     v.leadingAnchor.constraint(equalTo: body.leadingAnchor), v.trailingAnchor.constraint(equalTo: body.trailingAnchor)])
        current = v
    }

    // MARK: text rendering

    static func highlighted(_ text: String, _ tokens: [SyntaxToken]) -> NSAttributedString {
        let s = NSMutableAttributedString(string: text, attributes: [.font: Theme.paneFont, .foregroundColor: Theme.text])
        for t in tokens { s.addAttribute(.foregroundColor, value: Theme.syntax(t.kind), range: NSRange(location: t.range.lowerBound, length: t.range.count)) }
        return s
    }

    /// Line-based Markdown: headings, fenced code, bullets, and inline emphasis/code/links via Foundation.
    /// shortcut: no tables, nested lists or images; upgrade if the preview needs them.
    static func renderMarkdown(_ text: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var fenced = false
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13 * Theme.zoom), .foregroundColor: Theme.text]
        for raw in text.components(separatedBy: "\n") {
            var line = raw
            if line.hasPrefix("```") { fenced.toggle(); continue }
            if fenced { out.append(NSAttributedString(string: line + "\n", attributes: [.font: Theme.paneFont, .foregroundColor: Theme.secondary])); continue }
            var attrs = base
            if let h = line.firstIndex(where: { $0 != "#" }), h != line.startIndex, line[h] == " ", line.distance(from: line.startIndex, to: h) <= 6 {
                let level = line.distance(from: line.startIndex, to: h)
                line = String(line[line.index(after: h)...])
                attrs[.font] = NSFont.systemFont(ofSize: (22 - CGFloat(level) * 2) * Theme.zoom, weight: .bold)
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") { line = "• " + line.dropFirst(2) }
            let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnly)
            let inline = (try? AttributedString(markdown: line, options: opts)).map { NSMutableAttributedString($0) } ?? NSMutableAttributedString(string: line)
            let full = NSRange(location: 0, length: inline.length)
            inline.addAttributes(attrs.filter { $0.key != .font }, range: full)
            let size = (attrs[.font] as? NSFont)?.pointSize ?? 13
            let weight: NSFont.Weight = (attrs[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true ? .bold : .regular
            inline.addAttribute(.font, value: NSFont.systemFont(ofSize: size, weight: weight), range: full)
            // Foundation stores inline intents under this key: 1 emphasized, 2 strong, 4 code.
            inline.enumerateAttribute(NSAttributedString.Key("NSInlinePresentationIntent"), in: full) { v, r, _ in
                guard let i = v as? Int else { return }
                if i & 4 != 0 { inline.addAttribute(.font, value: Theme.paneFont, range: r) }
                else if i & 2 != 0 { inline.addAttribute(.font, value: NSFont.systemFont(ofSize: size, weight: .bold), range: r) }
                else if i & 1 != 0 { inline.addAttribute(.font, value: NSFontManager.shared.convert(NSFont.systemFont(ofSize: size), toHaveTrait: .italicFontMask), range: r) }
            }
            out.append(inline); out.append(NSAttributedString(string: "\n", attributes: attrs))
        }
        return out
    }

    static func textScroll(_ s: NSAttributedString, wrap: Bool, numbers: Bool) -> NSScrollView {
        let sv = NSScrollView(); sv.hasVerticalScroller = true; sv.hasHorizontalScroller = !wrap; sv.drawsBackground = true; sv.backgroundColor = Theme.paneBg
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        tv.isEditable = false; tv.isSelectable = true; tv.drawsBackground = true; tv.backgroundColor = Theme.paneBg
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.isRichText = true; tv.usesFindBar = true
        tv.isVerticallyResizable = true; tv.isHorizontallyResizable = !wrap
        tv.autoresizingMask = wrap ? [.width] : []
        tv.textContainer?.widthTracksTextView = wrap
        tv.textContainer?.containerSize = NSSize(width: wrap ? 400 : CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.textStorage?.setAttributedString(s)
        sv.documentView = tv
        if numbers { sv.verticalRulerView = LineNumberRuler(tv); sv.hasVerticalRuler = true; sv.rulersVisible = true }
        return sv
    }
}

/// Line numbers in a ruler; numbers only paragraph starts (wrapped continuations stay blank).
final class LineNumberRuler: NSRulerView {
    private weak var tv: NSTextView?
    private var starts: [Int] = []
    init(_ tv: NSTextView) {
        self.tv = tv
        super.init(scrollView: tv.enclosingScrollView, orientation: .verticalRuler)
        clientView = tv; ruleThickness = 44
        let ns = tv.string as NSString
        var i = 0
        while i < ns.length { starts.append(i); i = NSMaxRange(ns.lineRange(for: NSRange(location: i, length: 0))) }
        if starts.isEmpty { starts = [0] }
    }
    required init(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        Theme.headerBg.setFill(); bounds.fill()
        let visible = tv.visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let first = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).location
        var line = max(0, (starts.lastIndex { $0 <= first }) ?? 0)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10 * Theme.zoom, weight: .regular), .foregroundColor: Theme.muted]
        lm.enumerateLineFragments(forGlyphRange: glyphs) { [self] frag, _, _, gr, _ in
            let ch = lm.characterRange(forGlyphRange: gr, actualGlyphRange: nil).location
            guard line < starts.count, starts[line] == ch else { return }
            let y = frag.minY - visible.minY + tv.textContainerInset.height
            let s = NSAttributedString(string: "\(line + 1)", attributes: attrs)
            s.draw(at: NSPoint(x: ruleThickness - 6 - s.size().width, y: y)); line += 1
        }
    }
}

/// CSV as a plain table; all parsing is Core.
enum CSVTableView {
    @MainActor static func make(_ t: CSVTable, keep: (AnyObject) -> Void) -> NSView {
        let cols = t.rows.map(\.count).max() ?? 0
        let sv = NSScrollView(); sv.hasVerticalScroller = true; sv.hasHorizontalScroller = true; sv.drawsBackground = true; sv.backgroundColor = Theme.paneBg
        let table = NSTableView(); table.usesAlternatingRowBackgroundColors = true; table.rowHeight = Theme.rowHeight
        table.backgroundColor = Theme.paneBg; table.gridStyleMask = .solidVerticalGridLineMask; table.gridColor = Theme.border
        for c in 0..<cols {
            let col = NSTableColumn(identifier: .init("c\(c)")); col.width = 120; col.title = t.rows.first.flatMap { c < $0.count ? $0[c] : nil } ?? ""
            table.addTableColumn(col)
        }
        let src = CSVSource(rows: Array(t.rows.dropFirst()))
        table.dataSource = src; table.delegate = src
        keep(src)                                   // NSTableView holds its data source weakly
        sv.documentView = table
        return sv
    }
    @MainActor final class CSVSource: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let rows: [[String]]
        init(rows: [[String]]) { self.rows = rows }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ tv: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
            guard let id = col?.identifier.rawValue, let c = Int(id.dropFirst()) else { return nil }
            let l = themedLabel(c < rows[row].count ? rows[row][c] : "", font: Theme.paneFont); return l
        }
    }
}

/// PDFKit viewer with a page indicator (continuous scrolling = paging).
final class PDFBox: NSView {
    private let pdf = PDFView(), label = themedLabel(font: Theme.ui, color: Theme.muted)
    init(url: URL) {
        super.init(frame: .zero)
        pdf.document = PDFDocument(url: url); pdf.autoScales = true; pdf.displayMode = .singlePageContinuous
        for v in [pdf, label] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([pdf.topAnchor.constraint(equalTo: topAnchor), pdf.leadingAnchor.constraint(equalTo: leadingAnchor),
            pdf.trailingAnchor.constraint(equalTo: trailingAnchor), pdf.bottomAnchor.constraint(equalTo: label.topAnchor, constant: -2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4), label.centerXAnchor.constraint(equalTo: centerXAnchor)])
        NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: pdf, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLabel() }
        }
        updateLabel()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func updateLabel() {
        guard let d = pdf.document, let p = pdf.currentPage else { return }
        label.stringValue = L("preview.page", d.index(for: p) + 1, d.pageCount)
    }
}
