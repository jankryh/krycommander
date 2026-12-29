# ADR 0015 — Button bar

Status: proposed (1.7)

## Context
Total Commander users expect a configurable button bar above the panels. Its buttons run internal commands, start programs with the selected files, or change to a folder. KryCommander already has one command registry (palette, menus, shortcuts; ADR 0011), user shell commands with placeholders (ADR 0012), and one settings file, `workspace.json`.

## Decision
- **Two action kinds.** `ButtonBarAction.command(id)` holds any `CommandRegistry` id, built-in or `user.<uuid>`. `.open(path, kind)` holds an absolute local path with kind `app`, `file` or `folder`. A user-command button is just its registry id, so it runs through `run(command:)`, the same path the palette uses: the same SFTP refusal, the same expansion, the same queue job and output sheet. The bar has no runner of its own.
- **No shell in the bar.** `.open` uses `NSWorkspace` with URLs only. An app gets the active pane's targets (marked items, else the cursor item) through the helper user commands use, and only in a local pane. A folder button moves the active pane.
- **Stored in `workspace.json`** as `buttonBar { items, visible }`, decoded tolerantly: a missing key gives the default bar, a bad item is dropped, items are sanitised and capped at 40. Edits are pure functions in Core (`add`, `remove`, `move`, `update`, `removeCommand`), so Linux CI tests them.
- **The kind of a dropped item is decided once**, when the button is added (off the main thread), and stored, not looked up on every click.

## Consequences
- Every built-in command, and every future one, can be put on the bar with no extra code.
- Deleting a user command also removes its buttons. An id unknown to this build (from a newer one) shows as a disabled button and is kept.
- An app or file that has moved shows "Not found" when clicked; the button is not removed automatically.

## Rejected
- **A third action kind holding its own shell template:** that would duplicate user commands and reopen placeholder expansion (see ADR 0014). Users create a user command and put it on the bar instead.
- **Selectors instead of registry ids:** they are not stable across builds and cannot be tested in Core.
- **A separate `toolbar.json`:** it would be a second settings file with its own migration story, for about 2 KB of data.
- **NSToolbar (the window toolbar):** it sits in the title bar, which already holds the custom title band; its customisation sheet is the system one (no accent, no "open with files"); and it cannot take file drops as new items.
- **Resolving the kind on every click:** that is file system work on the main thread for each click.
