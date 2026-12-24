# Changelog

## 1.2.0 (2026-12-24)

- Requires macOS 26 Tahoe or later (was macOS 14).

- Side rail: toolbar button, resizable width and collapsible sections, all remembered.
- Right-click menus for items and for empty space (Compress to ZIP creates the archive in the other pane, like Shift+Cmd+A).
- Tabs: close button, middle-click, tab menu, Shift+Cmd+T reopens the last closed tabs.
- Mouse selection like Total Commander: Cmd+click toggles, Shift+click marks a range.
- Select, deselect and invert by pattern (`+`, `-`, `*` with an empty filter; `*.jpg;*.png`).
- Finder tags: colour dots after the name and a Tags menu.
- Czech number and date formats when the UI is Czech (`776,9 GB`, `24.12.2026 11:20`).
- Behaviour change: with an empty filter, `+`, `-` and `*` no longer start a filter (use Cmd+F).
- In-app updates: Check for Updates… and an automatic daily check (Settings toggle). Every release DMG carries an Ed25519 signature that is verified before the image is mounted, followed by bundle id, strictly-newer version and build (no downgrades), code signature, same Team ID and Gatekeeper checks. The app is swapped after it quits, with rollback; no password prompt, quarantine is never removed. Release tooling: `Tools/sign_update.swift`; `release.sh` signs the DMG and can upload it with `UPLOAD=1`.

## 1.1.0

- New app icon with light and dark variants; macOS 26 and later switches it with the system appearance.
- Orange is the new default accent (a darker orange in light mode for contrast). Blue, green, purple and the system accent stay available in Settings.
- Language switch in Settings (System, English, Čeština).
- Help → Keyboard Shortcuts lists every shortcut from the menu.
- Documentation: README, contributing guide, MIT license.

## 1.0.0

First release.
- Two panes driven by the keyboard, `..` row, clickable path bar.
- Safe file operations with review, conflict policies, Trash instead of delete, journal and undo.
- Tabs, history, places and recent folders, command palette, filename search, folder sizes, zoom.
- ZIP browsing, creation and extraction.
- Preview pane (text with syntax highlighting, JSON, images, PDF) and a built-in text editor.
- Optional AI assistant (off by default): questions, read-only search and reviewed change proposals with batch undo.
- English and Czech UI.
