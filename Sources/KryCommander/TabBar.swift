import AppKit
import KryCommanderCore

/// One tab in the pane's tab bar: title, a × (on hover, always on the active tab, never on the only tab),
/// middle-click closes, right-click opens the tab menu. Rules (what may close) live in Core: `PaneTabs`.
final class TabItemView: NSStackView {
    var onSelect: (() -> Void)?, onClose: (() -> Void)?
    var onDuplicate: (() -> Void)?, onCloseOthers: (() -> Void)?
    private let title = NSButton(), close = NSButton()
    private let canClose: Bool, isActive: Bool

    init(label: String, active: Bool, canClose: Bool, paneActive: Bool = true) {
        self.canClose = canClose; isActive = active
        super.init(frame: .zero)
        spacing = 0
        for b in [title, close] { b.isBordered = false; b.focusRingType = .none; b.refusesFirstResponder = true }
        title.target = self; title.action = #selector(select)
        title.attributedTitle = NSAttributedString(string: " \(label) ", attributes: [
            .font: active ? Theme.monoBold : Theme.mono, .foregroundColor: active ? (paneActive ? Theme.accent : Theme.secondary) : Theme.muted,
            .underlineStyle: active ? NSUnderlineStyle.thick.rawValue : 0, .underlineColor: paneActive ? Theme.accent : Theme.muted])   // accent only in the focused pane
        close.target = self; close.action = #selector(closeClicked)
        close.attributedTitle = NSAttributedString(string: "× ", attributes: [.font: Theme.mono, .foregroundColor: Theme.secondary])
        close.toolTip = L("tab.closeHelp"); close.setAccessibilityLabel(L("tab.closeHelp"))
        showClose(canClose && active)
        addArrangedSubview(title)
        if canClose { addArrangedSubview(close) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The × keeps its slot (alpha, not isHidden: a hidden arranged view leaves the stack and the tab width jumps).
    private func showClose(_ on: Bool) { close.alphaValue = on ? 1 : 0; close.isEnabled = on }
    @objc private func select() { onSelect?() }
    @objc private func closeClicked() { onClose?() }
    override func mouseEntered(with e: NSEvent) { if canClose { showClose(true) } }
    override func mouseExited(with e: NSEvent) { showClose(canClose && isActive) }
    override func otherMouseUp(with e: NSEvent) { if e.buttonNumber == 2, canClose { onClose?() } else { super.otherMouseUp(with: e) } }
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        for (key, canDo, sel) in [("tab.close", canClose, #selector(closeClicked)), ("tab.closeOthers", canClose, #selector(closeOthers)),
                                  ("tab.duplicate", true, #selector(duplicate))] {
            let i = NSMenuItem(title: L(key), action: canDo ? sel : nil, keyEquivalent: ""); i.target = self; m.addItem(i)
        }
        return m
    }
    @objc private func closeOthers() { onCloseOthers?() }
    @objc private func duplicate() { onDuplicate?() }
}

extension PaneViewController {
    func closeTab(at i: Int) { syncTab(); if tabs.close(at: i) { loadTab() } }
    func closeOtherTabs(keeping i: Int) { syncTab(); tabs.closeOthers(keeping: i); loadTab() }
    func duplicateTab(at i: Int) { syncTab(); tabs.duplicate(at: i); loadTab() }
    func reopenTab() { syncTab(); if tabs.reopenClosed() { loadTab() } }
}
