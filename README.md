# KryCommander

A keyboard-first, two-pane file manager for macOS, inspired by Total Commander.

<p align="center"><img src="docs/images/icon.png" width="160" alt="KryCommander icon"></p>

KryCommander shows two folders side by side and lets you copy, move, rename and organise files without leaving the keyboard. Every operation is shown for review before it runs, nothing is ever deleted permanently (it goes to the Trash), and every change can be undone.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshot-dark.png">
  <img src="docs/images/screenshot-light.png" alt="KryCommander: two panes with a Swift project on the left and Documents with Finder tags on the right, favorites and recent folders in the side rail">
</picture>

**Requirements:** macOS 26 Tahoe or later, Apple Silicon.

## Install

With [Homebrew](https://brew.sh):

```bash
brew install --cask jankryh/tap/krycommander
```

Update later with `brew upgrade --cask krycommander`.

Or manually: download `KryCommander-<version>.dmg` from [Releases](../../releases/latest), open it and drag **KryCommander** to **Applications**.

The app is signed with a Developer ID and notarized by Apple, so it opens without a Gatekeeper warning.

## Features

- **Two panes, keyboard first.** Tab switches panes, Return opens, Cmd+↑ goes up, typing filters the list. A `..` row and a clickable path bar take you anywhere with the mouse too.
- **Safe file operations.** Copy, move, clone, rename, new folder and Move to Trash. Each operation is planned first and shown for review, with a conflict policy (stop and ask, skip, keep both, replace older, replace all). Files are never overwritten in place: a replaced file goes to the Trash.
- **Undo.** Every operation is recorded in a journal. Cmd+Z shows what undo will do and then reverses it, including Trash restores.
- **Tabs, history and favorites.** Tabs in each pane (close with ×, middle-click or the tab menu; Shift+Cmd+T reopens one), back and forward history, a resizable side rail with favorites you manage yourself (drag a folder in, reorder, Ctrl+1…9 to jump) and recent folders.
- **Mouse and patterns.** Total Commander style marking (Cmd+click, Shift+click), select or deselect by pattern such as `*.jpg;*.png`, right-click menus for items and empty space, Finder tag dots and a Tags menu. Sizes and dates follow the UI language.
- **Command palette.** Shift+Cmd+P runs any command by name or with a `/slash` command (`/zip`, `/sizes`, `/terminal`, …).
- **Search.** Recursive filename search (Shift+Cmd+F), find in files by text or regular expression (Option+Cmd+F) and folder sizes (Cmd+L).
- **Compare files.** A built-in side-by-side diff (`/diff`) with inline changes.
- **Branch view.** Cmd+B lists every file of a folder and its subfolders in one flat list you can copy, move or rename from.
- **Hex viewer and checksums.** A Text / Hex switch in the preview pane for files of any size; SHA-256, SHA-1 and MD5 checksums, saved as a sums file and verified later (`/checksum`, `/verify`).
- **Your shortcuts and commands.** Rebind any shortcut in Settings → Shortcuts; add your own shell commands in Settings → Commands and run them from the palette. F3 views, F4 edits.
- **Columns.** Right-click the table header for extension, kind, permissions, owner and created date.
- **APFS and iCloud.** Copies on the same APFS volume are instant clones. iCloud files show whether they are downloaded, with Download Now and Remove Download; nothing downloads an evicted file behind your back.
- **Background operations.** Copy, move, Trash, archive and sync run in a queue while you keep working. The Operations popover (Option+Cmd+J, or the status bar) shows progress, speed and time left, with pause, resume and cancel.
- **Archives.** Browse ZIP, 7z, RAR, ISO, tar, tar.gz, tar.bz2, tar.xz, cpio and xar like folders and extract by copying to the other pane. Create ZIP, tar.gz, tar.xz or 7z. Uses the tools built into macOS, no extra downloads.
- **Multi-Rename Tool.** Mark two or more items and press Shift+Cmd+R: name and extension masks (`[N]`, `[E]`, `[C]` counter, `[P]` parent folder, date parts), search and replace with regular expressions, case conversion, a live before/after list. Undoable.
- **Compare and sync folders** (`/sync`). Compare the two panes by size and date or by content, choose a direction per file, then Update both (never deletes) or Mirror one side (deletions go to the Trash). Reviewed and undoable.
- **Network and disks.** Connect to Server (Cmd+K) for SMB, NFS, AFP and WebDAV, with recent servers and SMB servers found on your network. Network and Disks sections in the side rail with eject, and a disk menu above each pane (Ctrl+Cmd+1 / Ctrl+Cmd+2).
- **View modes.** Brief, Full, Tree and Thumbnails per tab, from the View menu, the pane header or Option+Cmd+1…4.
- **Preview and editor.** A preview pane (Option+Cmd+P) for text with syntax highlighting, JSON, images and PDF. A built-in text editor (Cmd+E) for quick fixes.
- **AI assistant (optional, off by default).** Ask questions about your files and let the AI propose renames or moves. See [AI and privacy](#ai-and-privacy).
- **Look.** Dark and light mode, an orange accent (blue, green, purple or the system accent in Settings), zoom (Cmd+= / Cmd+-).
- **English and Czech.** The app follows your macOS language; pick another one in **Settings → Language**.
- **Signed in-app updates.** Check for Updates… downloads a release only if its Ed25519 signature and Developer ID checks pass. See [Updates](#updates).

## Updates

KryCommander checks GitHub Releases about 15 seconds after launch and then every 24 hours (**Settings → Check for updates automatically**, on by default), and on demand with **KryCommander → Check for Updates…**. Only the check goes to GitHub; nothing about you is sent.

Every release DMG has a detached Ed25519 signature (`KryCommander-<version>.dmg.sig`). Before installing, the app checks, in this order, and stops at the first failure: the signature (before the DMG is mounted), the bundle id, that the version and build number are strictly newer (no downgrades), the code signature, that the Team ID equals the running app's, and Gatekeeper. Then a small helper swaps `/Applications/KryCommander.app` after the app quits and restores the old copy if anything fails. It needs no administrator password and never removes quarantine attributes. Builds from source without a Developer ID, or apps outside `/Applications`, only show the release page. With Homebrew, `brew upgrade --cask krycommander` still works.

Release signing (maintainer): `swift Tools/sign_update.swift generate | sign <dmg> | verify <dmg> | export <file> | import <file>`. The private key lives only in the login Keychain; the public key is `Resources/update_public_key.txt`. See [ADR 0006](docs/adr/0006-in-app-updates.md).

## Keyboard shortcuts

Every command is in the menu bar with its shortcut, and **Help → Keyboard Shortcuts** lists them in the app. The most used ones:

| Action | Shortcut |
|---|---|
| Switch pane | Tab |
| Open file / enter folder | Return |
| Parent folder | Cmd+↑ |
| Mark item and move down | Space |
| Mark with the mouse | Cmd+click toggles, Shift+click marks a range |
| Filter the list | type, or Cmd+F |
| Copy / move to the other pane | Shift+Cmd+C / Shift+Cmd+M |
| Rename | Shift+Cmd+R, or click the name of the selected item again |
| New folder | Shift+Cmd+N |
| Clone (duplicate) | Cmd+D |
| Move to Trash | Cmd+Backspace |
| Undo | Cmd+Z |
| Quick Look | Cmd+Y |
| Preview pane / edit file | Option+Cmd+P / Cmd+E |
| Command palette | Shift+Cmd+P |
| Search file names | Shift+Cmd+F |
| Find in files | Option+Cmd+F |
| Branch view (flat list of a subtree) | Cmd+B |
| View / edit file (Total Commander keys) | F3 / F4 |
| Folder sizes | Cmd+L |
| Create or extract an archive | Shift+Cmd+A |
| Multi-Rename (2+ marked items) | Shift+Cmd+R |
| Connect to Server | Cmd+K |
| Disk menu above the left / right pane | Ctrl+Cmd+1 / Ctrl+Cmd+2 |
| View mode Brief / Full / Tree / Thumbnails | Option+Cmd+1 … 4 |
| Operations (background jobs) | Option+Cmd+J |
| Jump to favorite 1–9 | Ctrl+1 … 9 |
| New tab / close tab / reopen closed tab | Cmd+T / Cmd+W / Shift+Cmd+T |
| Select / deselect files by pattern, invert | + / - / * (with an empty filter) |
| Back / forward | Cmd+[ / Cmd+] |
| Go to folder | Shift+Cmd+G |
| Show hidden files | Shift+Cmd+. |
| Sort by name / date / size | Cmd+1 / Cmd+2 / Cmd+3 |
| Open Terminal here | Option+Cmd+T |
| Settings | Cmd+, |

KryCommander never takes over system shortcuts (Spotlight, Mission Control, screenshots).

## AI and privacy

The AI assistant is **off by default**. While it is off, KryCommander makes no network requests at all.

To turn it on, open **Settings → AI**, choose a provider (any OpenAI-compatible endpoint or Anthropic), enter the model and your API key, and add the folders the AI may look at.

- The **API key** is stored only in the macOS Keychain (item `KryCommander AI`). It is never written to settings, logs or the journal.
- The AI can only **read**: list folders, search names and contents, and read files, and only inside the folders you approved. Credential files (SSH keys, `.env` files and similar) are always excluded.
- The AI cannot change anything directly. It can only **propose** renames or moves. You review the list, untick what you don't want, and KryCommander runs the rest through the same safe file operations, all undoable as one batch.
- Your prompts and the file contents the AI reads are sent to the provider you chose, under that provider's terms.

## Your data

KryCommander keeps its data in `~/Library/Application Support/KryCommander/`:

| File | What it is |
|---|---|
| `workspace.json` | Open folders, tabs, favorites, appearance settings |
| `journal.jsonl` | Record of file operations, used for undo (last 1,000 operations) |
| `usage/` | Local usage log: which commands you use, errors, and AI prompts. Kept for 90 days, never sent anywhere. Turn it off or delete it in **Settings → Usage log**. `/usage` in the palette writes a readable report. |

To remove everything, quit the app, delete that folder, and delete the `KryCommander AI` item in Keychain Access.

## Build from source

You need Xcode 26 or later (for `swift`, `actool` and `codesign`) and [ImageMagick](https://imagemagick.org) for the icon (`brew install imagemagick`).

```bash
git clone https://github.com/jankryh/krycommander.git
cd krycommander
./build.sh                    # builds build/KryCommander.app
open build/KryCommander.app
```

`build.sh` signs with your Developer ID if one is in the Keychain, otherwise ad-hoc. `release.sh` additionally builds a notarized DMG and needs a notarytool profile (see the comment at the top of the script).

Run the tests:

```bash
swift test
```

The logic lives in `KryCommanderCore`, which uses only Foundation, so the tests also run on Linux (for example in the `swift` Docker image). The AppKit app in `Sources/KryCommander` only renders state and calls Core.

## Project layout

| Path | Contents |
|---|---|
| `Sources/KryCommanderCore` | All behaviour: listing, sorting, planning and running operations, background queue, journal and undo, archives, multi-rename, folder sync, network addresses, previews, AI loop |
| `Sources/KryCommander` | The macOS app (AppKit, a little SwiftUI for settings and dialogs) |
| `Tests/KryCommanderCoreTests` | Swift Testing suite for Core |
| `Resources` | Localizations (en, cs) and the app icon sources |
| `docs/adr` | Architecture decisions |

## Contributing

Bug reports and pull requests are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE) © Jan Kryhut
