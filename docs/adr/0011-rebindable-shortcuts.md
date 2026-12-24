# ADR 0011 — Rebindable shortcuts and F3 / F4

Status: proposed (1.4). Amends ADR 0004.

## Context
Up to 1.3 key equivalents are written twice: in `AppDelegate.buildMenu` and as display strings in `CommandRegistry`. Users coming from Total Commander want their own keys, and F3 (view) / F4 (edit). ADR 0004 says "every command is a main-menu item with a key equivalent" and "no function keys".

## Decision
- **The registry is the single source.** Every main-menu command with a key equivalent has a `CommandSpec` with its default chord. `AppDelegate` asks `ShortcutMap` for each item's chord and rebuilds the menu when the map changes; Help → Keyboard Shortcuts and the palette read the same map. A unit test fails when two default chords collide, so every new command is checked automatically.
- **Overrides.** `WorkspaceState.shortcuts: [commandID: chord]`; `""` = no shortcut. Unknown ids are dropped on load. One chord per command.
- **Validation in Core.** `ShortcutMap.validate` refuses macOS system chords (⌘Q, ⌘H, ⌥⌘H, ⌘M, ⌘Tab, ⌘Space, ⌃Space, ⌘\`, ⇧⌘3/4/5, ⌥⌘D, ⌥⌘Esc, ⌃ + arrows) and keys the pane needs without ⌘ or ⌃ (letters, digits, Space, Tab, Return, Esc, arrows, Backspace — they type the filter and move the cursor). F1–F12 alone are allowed. A clash with another command is reported and only replaced on confirmation.
- **F3 / F4.** The pane handles F3 (toggle viewer) and F4 (editor) as fixed extra keys next to ⌥⌘P and ⌘E. They are not rebindable and not shown as menu key equivalents (the menu keeps the ⌘ chords). On Mac keyboards they need fn unless the system setting "Use F1, F2, etc. keys as standard function keys" is on. This replaces ADR 0004's "No function keys" line; F5/F6/F8 stay unbound by default (but can be bound).
- **Storage format.** Chords are display strings (`⌥⌘F`), parsed by `KeyChord` (Core, no AppKit); the app maps them to `keyEquivalent` and modifier masks.

## Consequences
- Settings, menus and Help can no longer disagree.
- The menu rebuild on change is cheap (one menu bar).
- Users can bind F5/F6 to Copy/Move themselves, which keeps ADR 0004's default model for everybody else.

## Rejected
- Several chords per command or key sequences: more conflict rules and UI for little gain.
- A separate key handler outside the menu: loses discoverability and VoiceOver (ADR 0004).
- Making F3/F4 rebindable: they are a Total Commander habit, not a preference; two fixed keys keep the map simple.
