import AppKit
import KryCommanderCore

/// Hex viewer (V14 item 5): offset, 16 bytes, ASCII. Rows come from Core's `HexPager` (64 KiB pages, 8 cached), so a file of any size
/// opens at once; local files are memory-mapped, files on network volumes are read page by page (a mapped file on a vanished share would crash).
@MainActor final class HexView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let table = NSTableView(), scroll = NSScrollView()
    private let field = NSTextField(), note = themedLabel(font: Theme.ui, color: Theme.muted)
    private let pager: HexPager

    init(url: URL, size: Int64) {
        let local = (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) ?? false
        if local, size > 0, let mapped = try? Data(contentsOf: url, options: .alwaysMapped) {
            pager = HexPager(size: min(size, Int64(mapped.count))) { o, n in
                let s = Int(o), e = min(s + n, mapped.count)
                return s < e ? mapped.subdata(in: s..<e) : Data()
            }
        } else {
            pager = HexPager(size: size) { o, n in try FileChunkReader().read(url, offset: o, length: n) }
        }
        super.init(frame: .zero)
        let col = NSTableColumn(identifier: .init("hex")); col.resizingMask = .autoresizingMask
        table.addTableColumn(col); table.headerView = nil; table.rowHeight = Theme.rowHeight
        table.backgroundColor = Theme.paneBg; table.dataSource = self; table.delegate = self; table.allowsMultipleSelection = false
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.drawsBackground = true; scroll.backgroundColor = Theme.paneBg
        field.placeholderString = L("hex.goto"); field.font = Theme.ui; field.delegate = self
        field.target = self; field.action = #selector(go)
        let button = NSButton(title: L("hex.go"), target: self, action: #selector(go)); button.refusesFirstResponder = true
        let bar = NSStackView(views: [field, button, note]); bar.spacing = 8
        for v in [bar, scroll] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 4), bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            bar.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8), field.widthAnchor.constraint(equalToConstant: 220),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 4), scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func numberOfRows(in tableView: NSTableView) -> Int { Int(min(pager.rowCount, Int64(Int.max))) }

    func tableView(_ tv: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let l = themedLabel((try? pager.row(Int64(row))) ?? "", font: Theme.paneFont)
        l.lineBreakMode = .byClipping
        return l
    }

    @objc private func go() {
        guard let off = HexPager.parseOffset(field.stringValue, size: pager.size) else { note.stringValue = L("hex.invalid"); NSSound.beep(); return }
        note.stringValue = ""
        let row = Int(HexPager.row(containing: off))
        table.scrollRowToVisible(row); table.selectRowIndexes([row], byExtendingSelection: false)
    }
}
