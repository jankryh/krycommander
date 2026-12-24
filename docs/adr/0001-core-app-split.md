# ADR 0001 — Core / App split

Status: accepted

## Context
Most behaviour should be testable without a Mac (Linux CI, fast `swift test`); AppKit compiles only on macOS.

## Decision
All decisions (listing, sorting, filtering, selection, planning, conflicts, execution,
journal, undo, ZIP planning, previews parsing, AI loop and validation, usage log) live in
`KryCommanderCore` (Foundation only). Platform effects that Core cannot do on Linux are
protocols defined in Core and implemented in the app: `Trash` (`NSWorkspace.recycle`),
`VolumeResolver`, `Clock`, `HTTPTransport`, `JournalSink`. The app target renders state and
maps events to Core calls.

## Consequences
- Most behaviour is covered by tests that also run on Linux; the app layer stays thin.
- Core must avoid APIs missing in swift-corelibs (`trashItem`, `NSWorkspace`, `Compression`).
