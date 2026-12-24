# ADR 0008 — Archives beyond ZIP via the system `tar`

Status: proposed (1.3). Extends ADR 0002 (ZIP stays as it is).

## Context
Users want 7z, RAR, ISO and the tar family as folders. Foundation has no API for them and the project has no dependencies. macOS ships `/usr/bin/tar` = bsdtar 3.5.3 on libarchive 3.7.4, which on macOS 26 lists and extracts 7z, RAR (v4/v5), ISO 9660, tar (+ gzip, bzip2, xz), cpio and xar, and creates tar.gz, tar.xz and 7z.

## Decision
- **Formats.** `ArchiveFormat.detect(_:)` by file name: zip (ADR 0002 path, read/write), tar, tar.gz/tgz, tar.bz2/tbz/tbz2, tar.xz/txz, 7z, rar, iso, cpio, xar (read-only). Create: zip, tar.gz, tar.xz, 7z.
- **argv only.** Core builds the full argv (`ArchiveCommand`, same shape as `ZipCommand`); the app runs it with `Process`, never through a shell. Environment: `LC_ALL=C` (stable listing format), `COPYFILE_DISABLE=1` when creating (no `._` AppleDouble members). stdin is `/dev/null`; a GUI process has no controlling terminal, so bsdtar can never prompt for a passphrase.
  - list: `tar -t -v -f <archive>`
  - extract: `tar -x -f <archive> -C <staging> --no-same-owner --no-same-permissions --no-recursion -- <members…>` (members glob-escaped like `ZipCommand.escapeGlob`; no `-P`, so bsdtar's own refusal of absolute and `..` paths stays on)
  - create: `tar -c (-z | -J | --format 7zip) -f <staging-file> -C <parent> -- ./<name>…` (the `./` prefix stops names starting with `-` or `@` from being read as options or archive includes)
- **Listing parse in Core.** `TarListing.parse(_:referenceYear:)` reads `ls -l`-style lines: mode, link count, owner, group, size, date (`Mon dd hh:mm` or `Mon dd  yyyy`), name. The size and date are located by the first date match after the link count (owner names may contain spaces). bsdtar's escapes (`\ooo`, `\\`) are decoded; ` -> target` (symlink) and ` link to target` (hard link) are cut off. A line that does not parse makes the whole listing fail (`corruptArchive`) — fail closed. Tests use listings captured from bsdtar on a Mac and committed as text fixtures (Linux CI has GNU tar).
- **Unsafe members** are hidden from browsing and excluded from extraction, with a reason in the review: absolute path, a `..` component, leading `-`, NUL, empty name, symlink, hard link, device, FIFO.
- **Extract = temp, validate, then the normal plan.** Members are extracted into a fresh staging folder in the temp directory; `SafeExtract.validate(staging:outputs:)` then walks the staging folder with `lstat` and refuses if anything is not a regular file or folder, if any resolved path leaves the staging folder, or if an expected output is missing. Only after that the existing no-overwrite publish step (`ZipExecutor.extract`) moves the top-level outputs and journals them; undo trashes them. On refusal nothing is published; staging stays in temp (Core never deletes). The same validation is added to ZIP extraction.
- **Encrypted archives.** Exit status ≠ 0 with `ncrypt` or `assphrase` in stderr → `CoreError.encryptedArchive` ("encrypted archives are not supported"). Any other non-zero exit → `corruptArchive` with the first 500 characters of stderr in the log.
- **Timeouts and cancel.** Listing: 60 s, then SIGTERM, SIGKILL after 2 s, error shown. Extract and create run as queue jobs (ADR 0007) without a time limit; cancel sends SIGTERM (SIGKILL after 2 s).
- **Read-only.** Non-ZIP archive panes refuse insert, move, rename, Trash and drops (`DropRules`, `ZipPlanner.insert` → `unsupportedArchive`).

## Consequences
- Zero dependencies; formats depend on Apple's bsdtar build (verified on macOS 26 for 7z, tar.xz, ISO; the rest in the manual checks).
- Encrypted 7z/RAR, multi-part RAR and creating RAR are not possible.
- A big ISO or 7z is listed by a full scan each time the pane enters it; the listing is cached per archive `FileMark` for the session.

## Rejected
- Bundled 7-Zip / unrar: a dependency with license questions.
- Linking the system libarchive dylib with vendored headers: not public API, can break with an OS update.
- `tar -tf` (names only): no sizes or folder flags for the pane.
- Extracting the whole archive for every selection: slow for one file out of a large ISO; kept as the fallback if member patterns misbehave.
