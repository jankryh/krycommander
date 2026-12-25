# ADR 0004 — Keyboard model

Status: accepted

## Decision
- Every command is a main-menu item with a key equivalent (native, discoverable, VoiceOver-friendly).
- Tab / Shift+Tab switch panes; printable keys go to the pane filter.
- With an empty filter, `+` / `-` open a select / deselect pattern field and `*` inverts the marks; they start a filter only once it is not empty (⌘F types one).
- Space toggles mark (Total Commander habit); Quick Look is Cmd+Y (Finder's menu equivalent).
- Return opens / enters; Cmd+↑ parent; Cmd+Backspace Trash; Cmd+Z reviewed undo.
- No function keys; no system-reserved chords (Spotlight, Mission Control, screenshots, Spaces).

## Rejected
Windows-style Ctrl+Shift chords; F5/F6/F8; Ctrl+Space for Ask (macOS input source switch).

## Addendum (1.3): view modes
The arrow keys depend on the tab's view mode. Full: unchanged. Brief: ← / → move by one column. Thumbnails: ← / → move by one cell, ↑ / ↓ by one row. Tree: → expands (or goes to the first child), ← collapses (or goes to the parent), Return enters the folder. ⌥⌘1…4 switch the mode; ⌘1…3 keep sorting.
