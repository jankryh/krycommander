import AppKit
import KryCommanderCore

/// The command line above the action bar (1.6, ADR 0014): prompt (active folder) + one-line field.
/// It only reports what was typed; parsing, running and history are `MainWindow+CommandLine.swift` and Core.
@MainActor final class CommandLineBar: NSView, NSTextFieldDelegate {
    static let height: CGFloat = 26
    let field = NSTextField()
    private let prompt = themedLabel(color: Theme.accent)
    private let box = BoxView()
    private let inset = BoxView()   // the field's own border and background, so the bar does not read as a status line
    private var heightConstraint: NSLayoutConstraint?
    var onSubmit: ((String) -> Void)?
    var onEscape: (() -> Void)?
    var onEdit: (() -> Void)?
    /// `true` = Up (older), `false` = Down (newer); gets the current text, returns the text to show or nil.
    var onHistory: ((Bool, String) -> String?)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        box.fill = Theme.appBg; box.edges = [.top]; box.translatesAutoresizingMaskIntoConstraints = false
        prompt.lineBreakMode = .byTruncatingMiddle
        prompt.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.translatesAutoresizingMaskIntoConstraints = false; inset.translatesAutoresizingMaskIntoConstraints = false
        inset.fill = Theme.paneBg; inset.line = Theme.controlBorder; inset.edges = [.top, .bottom, .left, .right]
        field.font = Theme.mono; field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.textColor = Theme.text; field.delegate = self
        field.cell?.usesSingleLineMode = true; field.cell?.isScrollable = true; field.lineBreakMode = .byClipping
        field.placeholderString = L("cmdline.placeholder"); field.setAccessibilityLabel(L("menu.commandLine"))
        addSubview(box); box.addSubview(prompt); box.addSubview(inset); inset.addSubview(field)
        let h = heightAnchor.constraint(equalToConstant: Self.height)
        heightConstraint = h
        NSLayoutConstraint.activate([h,
            box.topAnchor.constraint(equalTo: topAnchor), box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor), box.trailingAnchor.constraint(equalTo: trailingAnchor),
            prompt.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10), prompt.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            prompt.widthAnchor.constraint(lessThanOrEqualTo: box.widthAnchor, multiplier: 0.4),
            inset.leadingAnchor.constraint(equalTo: prompt.trailingAnchor, constant: 6), inset.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            inset.topAnchor.constraint(equalTo: box.topAnchor, constant: 3), inset.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -3),
            field.leadingAnchor.constraint(equalTo: inset.leadingAnchor, constant: 6), field.trailingAnchor.constraint(equalTo: inset.trailingAnchor, constant: -6),
            field.centerYAnchor.constraint(equalTo: inset.centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError() }

    func setVisible(_ on: Bool) { isHidden = !on; heightConstraint?.constant = on ? Self.height : 0 }
    func setPrompt(folder: URL) { prompt.stringValue = (folder.path as NSString).abbreviatingWithTildeInPath + " ›"; prompt.textColor = Theme.accent }
    var isEditing: Bool { (window?.firstResponder as? NSTextView)?.delegate === field }

    func controlTextDidChange(_ n: Notification) { onEdit?() }
    func controlTextDidBeginEditing(_ n: Notification) { inset.line = Theme.accent; inset.needsDisplay = true }   // focus ring replacement
    func controlTextDidEndEditing(_ n: Notification) { inset.line = Theme.controlBorder; inset.needsDisplay = true }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)): onSubmit?(field.stringValue)
        case #selector(NSResponder.cancelOperation(_:)): field.stringValue = ""; onEdit?(); onEscape?()
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            if let t = onHistory?(sel == #selector(NSResponder.moveUp(_:)), field.stringValue) {
                field.stringValue = t; textView.setSelectedRange(NSRange(location: (t as NSString).length, length: 0))
            }
        default: return false
        }
        return true
    }
}
