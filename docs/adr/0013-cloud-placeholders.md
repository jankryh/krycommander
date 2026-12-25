# ADR 0013 — iCloud placeholders are never read

Status: proposed (1.4)

## Context
An iCloud Drive item that is not downloaded is a local placeholder. Opening it for reading starts a download and blocks until the whole file is local. 1.4 adds several readers (content search, file compare, hex viewer, checksums) on top of preview, Quick Look and thumbnails. Core is Foundation-only and runs on Linux, where `URLResourceValues` for ubiquitous items do not exist.

## Decision
- **State in Core, facts from the app.** Core `CloudState { local, downloaded, notDownloaded, downloading, uploading }` is computed from `CloudFacts` (is ubiquitous, downloading status, is downloading, is uploading, is uploaded), which the app reads with URL resource values. `CloudState.mayRead` is false for `notDownloaded` and `downloading`. A legacy `.name.icloud` stub name also counts as not downloaded.
- **One guard for every reader.** Every Core API that opens file contents takes an `isPlaceholder: (URL) -> Bool` closure and checks it before opening: `ContentSearch`, `FileCompare`, `HexPager`, `Checksum`, `ChecksumVerify`. The item is reported (skipped / "Not downloaded"), never read. `ThumbnailPolicy` takes the `CloudState`. The app passes one shared implementation.
- **Explicit actions only.** Download Now (`startDownloadingUbiquitousItem`) and Remove Download (`evictUbiquitousItem`) are the only ways the app changes a download state. They do not change path, name or content, so they bypass planner and journal (ADR 0003 covers file system changes, not cache state). Remove Download is offered only for fully uploaded items.
- **Display.** A badge in the name cell (all list modes) and the cursor item's state in the status bar; visible rows are re-read every 2 s only while one of them is transferring.
- **Scope.** iCloud Drive only. Other File Provider apps have their own semantics; their items are treated as normal files.

## Consequences
- Searching or hashing a folder with evicted files is honest: they are counted as skipped, not silently downloaded.
- Every future reader must take the closure; AC-54 checks the five current ones.
- The editor (`GuardedSave.load`) and archive browsing (`ZipReader`) read only on an explicit user open, same as Finder; FileMerge/opendiff on a placeholder downloads it (an explicit action).

## Rejected
- Reading placeholders and letting the system download: blocks for minutes, fills the disk, surprises the user.
- Coordinated reads (`NSFileCoordinator`) for search: still downloads.
- Polling all items continuously: needless work; transfers are rare.
