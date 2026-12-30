# Changelog

## 1.7.1 (2026-12-30)

- **Crash after wake fixed.** The app could quit right after the Mac woke from sleep with two displays attached (an AppKit assertion about the title-bar sidebar button). The button now lives in the window's own title band; the window title text is hidden because the button would sit on it (the Window menu still shows the name).

## 1.7.0 (2026-12-29)

- **Button bar.** A thin row of buttons above the panes, like the Total Commander button bar. A button runs any command (including your user commands), opens an app with the selected files, opens a file, or switches the active pane to a folder. Drop an app, file or folder on the bar to add it; right-click a button to edit or remove it; Settings → Toolbar… to reorder and pick icons. View → Button Bar turns it off. Default set: Refresh, Compare folders, Folder sizes, Terminal, Find.
- **Direction arrow.** While you drag between the panes, or while the Copy/Move review for a pane-to-pane operation is open, an arrow in the app accent crosses the divider from the source to the target pane with "Copy 3 → Documents"; a move is dashed. Not shown for Finder drops, server uploads or archives; no animation with Reduce Motion.
- **Sorting fixes (known limits of 1.6).** A header click is no longer lost when the reload it waited for fails, and a size sort no longer runs on the main thread.
- **Small app icon.** The 16 and 32 px icon has a bolder arrow and no thin stripes, so it reads in lists and menus.

## 1.6.2 (2026-12-27)

- **Shift-drag works in the list view.** Shift-click still marks a range, and a Shift-drag now starts and asks Copy or Move on drop (in 1.6.1 it worked only in Thumbnails and Brief).
- **License in the app.** About KryCommander shows the MIT copyright line, and the DMG carries `LICENSE.txt`.
- **Right-button drag** between panes always asks Copy or Move on drop; a right click without moving still opens the context menu.

## 1.6.1 (2026-12-27)

- **iCloud symbol.** Cloud-only, downloading and uploading items show an outlined cloud right after the name in every view (Full, Brief, Thumbnails), in the app accent colour, instead of a small text glyph.
- **Accent changes apply everywhere at once.** The pane's accent line, the active tabs and the Settings controls follow a new accent without a relaunch.
- **Git column** can be resized like the other extra columns and its header fits; View → Git Column shows a checkmark, and the status bar says that the column appears only inside a git repository.
- **Calmer chrome.** Only the focused pane shows the accent on its active tab and view switcher; the cursor is an outline, so it no longer looks like a selection (marked items keep the tint, and a check in Thumbnails); column lines stop at the last row; the function-key bar has no outlines (a fill on hover); the filter field is rounded with a magnifier; lighter separators in light mode.
- **Shift-drag asks.** Dropping with Shift held opens a small menu with Copy and Move (the usual choice preselected); Esc cancels.
- **Side rail editing.** A + on Favorites adds the current folder, a + on Network opens Connect to Server; saved servers can be renamed; a found or mounted server can be saved to Network from its context menu.
- **View → Show Hidden Files** shows a checkmark when on.
- **Thumbnails** show Finder tag dots and `..` as an up arrow. **Favourites** in the side rail have icons like Network and Volumes.

## 1.6.0 (2026-12-27)

Polish: command line, large folders, one look.

- **Command line.** A one-line shell above the action bar (View → Command Line, Option+Cmd+K). `cd` moves the active pane; any other text runs through your shell from the active folder as a background job with Cancel. No placeholders: the command line sends the text to zsh exactly as typed; ⌘↩ inserts the name under the cursor, quoted. Local folders only; Up and Down walk the history.
- **Large folders.** Listing, sorting and the first filter pass run off the main thread; the cursor and focus moves are constant time; one load/sort model keeps the newest listing on screen whatever order loads and header clicks arrive in. 100,000 files stay responsive. Known limits (1.7): a header click is lost when the reload it waited for fails; a size sort re-sorts on the main thread while folder sizes arrive; one update under heavy CPU load can take about 0.4 s; the filter costs about 50 ms per key at 100,000 files.
- **Join** re-checks the parts after reading and refuses a part that is a symlink or changed while it was read.
- **Automation log.** `krycommander://` requests leave one redacted line in the unified log (category `automation`): no folder path, no query value.
- **One look.** Every sheet and window shares the same margins (16 pt sheets, 12 pt windows), widths (460, 560, 720), typography and button row: Cancel left of the main button, Return runs the main button; SFTP delete and Trust host key never answer to Return. The Diff window and the command line follow the app accent.
- **Strings.** Czech plural forms for SFTP queue titles; split presets read MiB; a test keeps the English and Czech files in step (same keys, same format specifiers, all plural forms).

## 1.5.0 (2026-12-26)

Remote and automation.

- **SFTP panes.** Connect to a server over SFTP (Cmd+K, `sftp://user@host/path`), browse it like a folder, copy to and from it, rename, create folders and delete (permanent, with a clear warning). Uses the system OpenSSH with your keys and `~/.ssh/config`; unknown host keys are shown with their fingerprint before you trust them.
- **Git column** (`/git`). A status column and branch label for folders inside a git repository. It never runs a program named by the repository, and stays off on git older than 2.31.
- **Find duplicates** (`/dupes`). Identical files by size, a short prefix hash and SHA-256; mark all but the newest or oldest and move the rest to the Trash. A group always keeps one file.
- **Open from outside**: `krycommander://open?path=…&pane=left|right`, `krycommander://reveal?path=…` and `krycommander://command?id=…` for scripts, Shortcuts ("Open URLs") and other apps. Only absolute local paths and a short list of commands that change no files are accepted (no copy, move, Trash, user commands or Terminal); at most 5 requests per 2 seconds, ignored while a sheet is open.
- **Split and join** (`/split`, `/join`). Cut a file into `.001`, `.002`, … parts (100 MB, 650 MB, 700 MB, 4 GB − 1 B for FAT32 or a custom size, at most 999 parts) with a `.sha256` file next to them; join from the `.001` file, verified against that file before the result appears. Reviewed, run in the background queue, cancellable, undoable with Cmd+Z.
- **Colour rules** (`/colors`, Settings → Colours). Ordered rules such as `*.pdf` → red or `node_modules` (folders) → grey; the first match colours the name in every view mode.
- Child processes of SFTP and git now end together with their parent on timeout or cancel; the duplicate finder re-checks that a kept copy still exists before it plans the Trash.

## 1.4.0 (2026-12-25)

Compare and find.

- **Find in files** (Option+Cmd+F, `/grep`). Search file contents by text or regular expression, whole word and case options, a name filter and subfolders. Results stream in with the line and a highlighted snippet; Return shows the file in the pane, Cmd+E or F4 opens it in the editor. UTF-8, UTF-16 and Czech legacy encodings are found; binary, very large and not-downloaded iCloud files are skipped and listed.
- **Compare files** (`/diff`, context menu). A built-in side-by-side diff with line numbers, inline changes, next and previous change and an ignore-whitespace option; binary files report the first differing byte.
- **Custom shortcuts** in Settings → Shortcuts: record a new chord for any command, with conflict warnings; system shortcuts are protected. F3 views and F4 edits, like Total Commander.
- **User commands** in Settings → Commands: your own shell commands with `%s` (marked files), `%d` (folder) and other placeholders, safely quoted, run from the palette with their output in a sheet or in Terminal.
- **Extra columns**: extension, kind, permissions, owner and created date, chosen per pane by right-clicking the table header, sortable.
- **Branch view** (Cmd+B, `/branch`): all files of a folder and its subfolders in one flat list with a Path column; copy, move, rename and delete work on it and keep the folder structure.
- **Hex viewer**: a Text / Hex switch in the preview pane, opens files of any size instantly, Go to offset.
- **Checksums** (`/checksum`, `/verify`): SHA-256, SHA-1 or MD5 for marked files in the background, copy or save as a sums file next to them; verify a `.sha256` / `.sha1` / `.md5` file (GNU and BSD formats) with a pass, fail and missing summary. Paths outside the sums file's folder are never read.
- **APFS clones**: copying within the same APFS volume clones files, so a copy is instant and takes no extra space until changed.
- **iCloud state**: badges for files that are not downloaded, downloading or uploading, in every view mode and in the status bar; Download Now and Remove Download in the context menu (`/download`, `/evict`). Previews, search, compare, checksums and Quick Look never download an evicted file by accident.
- The side rail reacts to a click anywhere on a row, and its selection, the view-mode switch and the other controls use the app accent.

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
