# Changelog

## 1.3.1 (2026-12-25)

- The view-mode switch in each pane header, the preview mode switch and the controls in sheets and popovers use the app accent (orange by default) instead of the system blue.
- Release tooling: notarization with an App Store Connect API key.

## 1.3.0 (2026-12-25)

The popular features: what Total Commander users miss first.

- **Background operations.** Copy, move, Trash, archive and sync run in a queue off the main thread; the window stays usable. The Operations popover in the status bar shows progress, speed, ETA, pause, resume and cancel per job, and per-item failures with retry or skip. A cancelled job leaves an undoable journal of what was done.
- **Archives beyond ZIP.** Browse 7z, RAR, ISO, tar, tar.gz, tar.bz2, tar.xz, cpio and xar like folders (Return enters), extract by copying to the other pane, Quick Look inside. Create tar.gz, tar.xz and 7z next to ZIP. Uses the system `tar` (libarchive), no extra dependencies. Path-traversal and symlink-escape protection.
- **Multi-Rename Tool** (Shift+Cmd+R with 2+ marked items). Name and extension masks with `[N]`, `[E]`, `[C]` counter, `[P]` parent folder, date parts and `[N2-5]` ranges; search and replace with regex; case conversion; live before/after list; invalid and duplicate names block Start; undoable.
- **Compare and sync folders.** Compare the two panes by size and date or by content, with subfolders and a filter. Per-row direction you can override, Update both (never deletes) or Mirror (deletions go to Trash). One reviewed, undoable plan run in the background.
- **Network and volumes.** Connect to Server (Cmd+K) for SMB, NFS, AFP and WebDAV (https), with recent servers; Bonjour discovery of SMB servers; Network and Disks sections in the side rail with eject; a disk menu above each pane (Ctrl+Cmd+1 / Ctrl+Cmd+2). A sleeping NAS no longer freezes the window.
- **View modes per tab.** Brief (names in columns), Full (table), Tree (folders) and Thumbnails (with a size slider), from the View menu, the pane header or Option+Cmd+1…4.
- **Favorites** replace Places: drag a folder in, reorder by dragging, rename, remove, Show in Finder, Ctrl+1…9 jumps to favorite 1–9. New installs start with Home, Desktop, Documents, Downloads and Applications; mounted volumes now live under Network and Disks.
- Czech plural forms in summaries; the Operations popover stays on screen in full screen.
- Multi-Rename counters with extreme start or step values no longer crash the app.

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
