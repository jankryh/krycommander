# KryCommander

A keyboard-first, two-pane file manager for macOS, inspired by Total Commander. Free and open source ([MIT](LICENSE)).

<p align="center"><img src="docs/images/icon.png" width="160" alt="KryCommander icon"></p>

KryCommander shows two folders side by side and lets you copy, move, rename and organise files without leaving the keyboard. Every operation is shown for review before it runs, nothing is ever deleted permanently (it goes to the Trash), and every change can be undone.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshot-dark.png">
  <img src="docs/images/screenshot-light.png" alt="KryCommander: a Swift project with the Git status column on the left, Documents with Finder tags on the right, the command line and the function-key bar below">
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
- **SFTP, git and duplicates (1.5).** SFTP panes through the system OpenSSH (Cmd+K), a Git status column (`/git`) that never runs repository-defined programs, and a duplicate finder (`/dupes`) that moves extra copies to the Trash and always keeps one.
- **Automation (1.5).** `krycommander://open?path=…&pane=left|right`, `krycommander://reveal?path=…` and `krycommander://command?id=…` open folders, reveal files and run a short list of commands that change no files. See [Automation and Shortcuts](#automation-and-shortcuts--automatizace-a-zkratky).
- **Split and join (1.5).** `/split` cuts a file into `.001`, `.002`, … parts with a `.sha256` file; `/join` on the `.001` file verifies the checksum before the result appears. Reviewed, in the background queue, undoable.
- **Colour rules (1.5).** Settings → Colours: ordered patterns such as `*.pdf` or `node_modules` give names a colour; the first match wins.
- **Button bar (1.7) / Lišta tlačítek (1.7).** Buttons above the panes run any command or user command, open an app with the selected files, a file, or a folder; drop an item on the bar to add it, right-click to edit, View → Button Bar to hide it. *Tlačítka nad panely spustí příkaz, otevřou aplikaci s vybranými soubory, soubor nebo složku; přetažením přidáš, pravým tlačítkem upravíš.*
- **Direction arrow (1.7) / Šipka směru (1.7).** Dragging between the panes or reviewing a pane-to-pane copy or move draws an accent arrow across the divider with the item count and the target folder; a move is dashed. *Při kopírování nebo přesunu mezi panely ukáže šipka přes dělič, kam to jde.*
- **Command line (1.6) / Příkazová řádka (1.6).** A one-line shell above the action bar (View → Command Line, Option+Cmd+K focuses it): `cd` moves the active pane, anything else runs in the background queue with Cancel; Cmd+Return inserts the name under the cursor, quoted. Local folders only. *Příkazy se spouštějí z aktivní složky; `cd` přepne aktivní panel, ostatní jde do fronty na pozadí se Zrušit; Cmd+Return vloží název souboru pod kurzorem. Jen lokální složky.*
- **Large folders (1.6) / Velké složky (1.6).** Listing, sorting and filtering run off the main thread, so 100,000 files stay responsive; the cursor and the filter no longer scan the whole list. *Načítání, řazení a filtr běží mimo hlavní vlákno; 100 000 souborů zůstává svižných.* Known limits, planned for 1.7 / známá omezení do 1.7: a header click is lost when the reload it waited for fails; sorting by size re-sorts on the main thread while folder sizes arrive; one list update under heavy CPU load can take about 0.4 s at 100,000 files; typing in the filter costs about 50 ms per key at 100,000 files; a cancelled SFTP, ZIP or branch listing that is already running still finishes, but is dropped.
- **Consistent sheets (1.6) / Jednotné dialogy (1.6).** Every sheet and window uses the same margins, widths and button row: Cancel left of the main button, Return runs the main button, Esc cancels; permanent actions (SFTP delete, trusting a host key) never answer to Return. The app accent colours the highlights everywhere. *Všechny dialogy mají stejné okraje, šířky a řadu tlačítek (Zrušit vlevo od hlavního); trvalé akce neodpovídají na Return.*
- **Logs (1.6).** Automation requests leave one redacted line in the unified log (`subsystem == "dev.kryhut.KryCommander"`, category `automation`); it never contains a folder path or a query value. *Požadavky `krycommander://` zanechají v systémovém logu jeden anonymizovaný řádek bez cest.*
- **Preview and editor.** A preview pane (Option+Cmd+P) for text with syntax highlighting, JSON, images and PDF. A built-in text editor (Cmd+E) for quick fixes.
- **AI assistant (optional, off by default).** Ask questions about your files and let the AI propose renames or moves. See [AI and privacy](#ai-and-privacy).
- **Look.** Dark and light mode, an orange accent (blue, green, purple or the system accent in Settings), zoom (Cmd+= / Cmd+-).
- **English and Czech.** The app follows your macOS language; pick another one in **Settings → Language**.
- **Signed in-app updates.** Check for Updates… downloads a release only if its Ed25519 signature and Developer ID checks pass. See [Updates](#updates).

## Automation and Shortcuts / Automatizace a zkratky

**English.** KryCommander registers the `krycommander://` scheme.

| URL | What it does |
|---|---|
| `krycommander://open?path=%2FUsers%2Fme%2FDocuments&pane=right` | Opens the folder in the left or right pane (a file is revealed instead). `pane` is optional. |
| `krycommander://reveal?path=%2FUsers%2Fme%2Fa.pdf` | Opens the parent folder with the cursor on the item. |
| `krycommander://command?id=viewTree` | Runs one of: `newTab`, `refresh`, `hidden`, `back`, `forward`, `home`, `goTo`, `search`, `findInFiles`, `findDuplicates`, `sizes`, `togglePreview`, `toggleRail`, `jobs`, `viewBrief`, `viewFull`, `viewTree`, `viewThumbnails`, `branchView`, `gitColumn`, `zoomIn`, `zoomOut`, `zoomReset`. |

Paths must be absolute (or start with `~/`), percent-encoded, without `.` or `..` parts, at most 4,096 bytes, local only. Everything else (copy, move, Trash, rename, user commands, Terminal, AI) is refused, and never runs without the normal review sheet. At most 5 requests per 2 seconds; a request is ignored while a sheet is open. A web page that opens such a link makes the browser ask you first.

**Shortcuts recipe.** In the Shortcuts app add the action **Open URLs** and give it, for example, `krycommander://open?path=%2FUsers%2Fme%2FDownloads&pane=left`. In Terminal: `open 'krycommander://command?id=viewFull'`. (Native App Intents are not part of 1.5: the Swift package build does not produce the metadata they need.)

**Česky.** KryCommander se hlásí ke schématu `krycommander://`.

- `krycommander://open?path=…&pane=left|right` otevře složku v levém nebo pravém panelu (u souboru ho zobrazí v jeho složce); `pane` je volitelný.
- `krycommander://reveal?path=…` otevře nadřazenou složku s kurzorem na položce.
- `krycommander://command?id=…` spustí jen příkaz z krátkého seznamu, který nemění soubory (přehled výše).

Cesta musí být absolutní (nebo začínat `~/`), zakódovaná procenty, bez částí `.` a `..`, nejvýš 4 096 bajtů a jen místní. Všechno ostatní (kopírování, přesun, Koš, přejmenování, vlastní příkazy, Terminál, AI) se odmítne a nikdy neběží bez běžného náhledu. Nejvýš 5 požadavků za 2 sekundy; při otevřeném okně s dotazem se požadavek ignoruje. Když odkaz otevře webová stránka, prohlížeč se nejdřív zeptá tebe.

**Recept pro Zkratky.** V aplikaci Zkratky přidej akci **Otevřít URL** a vlož třeba `krycommander://open?path=%2FUsers%2Fjmeno%2FDownloads&pane=left`. V Terminálu: `open 'krycommander://command?id=viewFull'`. (Nativní App Intents v 1.5 nejsou: build přes Swift Package nevytváří metadata, která potřebují.)

**Rozdělení a spojení souborů / Split and join.** `/split` rozdělí soubor na díly `.001`, `.002`, … (100 MB, 650 MB, 700 MB, 4 GB − 1 B pro FAT32 nebo vlastní velikost, nejvýš 999 dílů) a vedle nich zapíše `.sha256`; `/join` na souboru `.001` díly spojí a před vznikem výsledku ověří kontrolní součet. Díly ani výsledek se nikdy nepřepíšou; ⌘Z je odebere do Koše. Barevná pravidla jsou v **Nastavení → Barvy** (`/colors`): první pravidlo, které sedí, obarví název.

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

KryCommander is free and open source under the [MIT License](LICENSE) © Jan Kryhut: you may use, copy, modify and redistribute it, also commercially, as long as the copyright and license notice stay with it. It is provided as is, without warranty.
