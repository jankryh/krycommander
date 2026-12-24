# ADR 0002 — ZIP via system tools + Core directory reader

Status: accepted

## Context
M2 needs ZIP browse/create/extract. Constraint: no third-party dependency without reason; prefer a
platform tool/API. Foundation has no ZIP API; Apple's `Compression`/`AppleArchive` are
macOS-only and AppleArchive is not ZIP.

## Decision
- **Browse:** pure-Swift reader in Core parses the End Of Central Directory and central
  directory (names, sizes, method, flags). No decompression needed; testable on Linux.
- **Create:** `/usr/bin/ditto -c -k --keepParent <src…> <staging.zip>` (Finder's own
  "Compress"; keeps macOS metadata), then published to the final unique name by a no-overwrite move.
- **Extract:** `/usr/bin/unzip -qq <zip> [members…] -d <staging dir>` into a fresh staging folder
  next to the destination, then the normal planner moves top-level outputs (no overwrite/merge).
- Core builds the exact argv (`ZipCommand`); the app runs it with `Process` (no shell string).

## Consequences
- Zero dependencies; both tools ship with macOS.
- ZIP64, encrypted and split archives are reported unsupported (reader refuses ZIP64).
- Rejected: ZIPFoundation (dependency), libarchive/zlib C module (build complexity), own inflate (code).
