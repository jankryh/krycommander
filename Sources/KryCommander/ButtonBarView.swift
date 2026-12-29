import AppKit
import KryCommanderCore

/// One button of the bar. Never takes keyboard focus (the palette is the keyboard path); hover and press use the app accent.
@MainActor final class BarButton: NSButton {
    var onEdit: (() -> Void)?, onRemove: (() -> Void)?
    private var hovering = false { didSet { restyle() } }

    init(symbol: String, label: String, tip: String, enabled: Bool) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false; bezelStyle = .regularSquare; setButtonType(.momentaryChange)
        refusesFirstResponder = true; focusRingType = .none
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: ButtonBar.fallbackSymbol, accessibilityDescription: nil)
        imagePosition = label.isEmpty ? .imageOnly : .imageLeading
        title = label; font = Theme.mono; imageHugsTitle = true
        toolTip = tip; setAccessibilityLabel(label.isEmpty ? tip : label)
        isEnabled = enabled
        wantsLayer = true; layer?.cornerRadius = 4
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    private var pressed = false { didSet { restyle() } }
    /// `super.mouseDown` tracks until the button goes up, so the press fill lasts exactly that long.
    override func mouseDown(with event: NSEvent) { pressed = true; super.mouseDown(with: event); pressed = false }

    func restyle() {
        let on = isEnabled && (hovering || pressed)
        layer?.backgroundColor = on ? Theme.accent.withAlphaComponent(pressed ? 0.22 : 0.12).cgColor : nil
        contentTintColor = !isEnabled ? Theme.muted : on ? Theme.accent : Theme.secondary
        attributedTitle = NSAttributedString(string: title, attributes: [.font: Theme.mono, .foregroundColor: contentTintColor ?? Theme.secondary])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        let e = NSMenuItem(title: L("bar.edit"), action: #selector(editItem), keyEquivalent: ""), r = NSMenuItem(title: L("bar.remove"), action: #selector(removeItem), keyEquivalent: "")
        for i in [e, r] { i.target = self; m.addItem(i) }
        return m
    }
    @objc private func editItem() { onEdit?() }
    @objc private func removeItem() { onRemove?() }
}

/// The button bar row (ADR 0015): draws the buttons and reports clicks and drops through closures. No editing UI,
/// no persistence, no execution: `MainWindow+ButtonBar.swift` and Core decide.
@MainActor final class ButtonBarView: NSView {
    static let height: CGFloat = 30
    private let box = BoxView(), stack = NSStackView()
    private var heightConstraint: NSLayoutConstraint?
    var onRun: ((ButtonBarItem) -> Void)?, onEdit: ((ButtonBarItem) -> Void)?, onRemove: ((ButtonBarItem) -> Void)?
    var onDrop: (([URL]) -> Void)?
    private var current: ButtonBar = .defaults, registry = CommandRegistry()

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        box.fill = Theme.headerBg; box.edges = [.bottom]; box.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal; stack.spacing = 2; stack.alignment = .centerY; stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box); box.addSubview(stack)
        let h = heightAnchor.constraint(equalToConstant: Self.height)
        heightConstraint = h
        NSLayoutConstraint.activate([h,
            box.topAnchor.constraint(equalTo: topAnchor), box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor), box.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8), stack.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -8)])
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    func setVisible(_ on: Bool) { isHidden = !on; heightConstraint?.constant = on ? Self.height : 0 }

    func rebuild(_ bar: ButtonBar, registry: CommandRegistry) {
        current = bar; self.registry = registry
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        for item in bar.items {
            var tip = item.label, enabled = true
            switch item.action {
            case .command(let id):
                if let spec = registry.commands.first(where: { $0.id == id }) { if tip.isEmpty { tip = spec.title ?? L(spec.titleKey) } }
                else { tip = L("bar.unknown"); enabled = false }      // from a newer build or a hand edit: kept, drawn disabled
            case .open(let path, _): if tip.isEmpty { tip = (path as NSString).lastPathComponent }
            }
            let b = BarButton(symbol: item.symbol, label: item.label, tip: tip, enabled: enabled)
            b.target = self; b.action = #selector(clicked(_:))
            b.identifier = NSUserInterfaceItemIdentifier(item.id.uuidString)
            b.onEdit = { [weak self] in self?.onEdit?(item) }
            b.onRemove = { [weak self] in self?.onRemove?(item) }
            stack.addArrangedSubview(b)
        }
    }

    /// Accent change or appearance switch: the hover tint and the bar fill follow at once.
    func refreshAccent() {
        box.fill = Theme.headerBg; box.line = Theme.border; box.needsDisplay = true
        for case let b as BarButton in stack.arrangedSubviews { b.restyle() }
    }

    @objc private func clicked(_ b: NSButton) {
        guard let id = b.identifier?.rawValue, let item = current.items.first(where: { $0.id.uuidString == id }) else { return }
        onRun?(item)
    }

    // MARK: drop = add a button (the app decides the kind off main)

    private func urls(_ s: any NSDraggingInfo) -> [URL] {
        (s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { urls(sender).isEmpty ? [] : .copy }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let u = urls(sender)
        guard !u.isEmpty else { return false }
        onDrop?(u); return true
    }
}
