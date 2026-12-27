import SwiftUI

/// The three sheet widths (pt). Heights stay per sheet.
enum SheetWidth: CGFloat { case s = 460, m = 560, l = 720 }

extension View {
    /// Sheet content: 16 pt padding and one of the standard widths. Windows use `.padding(12)` instead.
    func sheetChrome(_ width: SheetWidth, height: CGFloat? = nil) -> some View { padding(16).frame(width: width.rawValue, height: height) }
}

/// The button row of a sheet: Spacer, then Cancel left of the primary button. The primary button is the default (Return);
/// a destructive primary never is: Cancel takes Return instead (the caller adds `.onExitCommand` for Esc).
struct SheetButtons: View {
    var cancel: (() -> Void)?
    let primary: () -> Void
    let primaryTitle: String
    var destructive = false
    var disabled = false

    var body: some View {
        HStack(spacing: 8) {
            Spacer()
            if let cancel {
                if destructive { Button(L("review.cancel"), action: cancel).keyboardShortcut(.defaultAction) }
                else { Button(L("review.cancel"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction) }
            }
            if destructive { Button(primaryTitle, role: .destructive, action: primary).disabled(disabled) }
            else { Button(primaryTitle, action: primary).keyboardShortcut(.defaultAction).disabled(disabled) }
        }
    }
}
