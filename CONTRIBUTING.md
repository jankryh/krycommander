# Contributing to KryCommander

Thanks for helping. Bug reports, ideas and pull requests are all welcome.

## Reporting a bug

Open an issue with:
- what you did, what you expected and what happened,
- your macOS version and the KryCommander version (**KryCommander → About**),
- for file-operation bugs, the folder structure involved (names are enough, not the files).

Please don't attach private files or API keys.

## Development setup

- macOS 26+ with Xcode 26+ to build and run the app (`./build.sh`).
- `swift test` runs the Core test suite. It also runs on Linux, so you can work on Core without a Mac:
  ```bash
  docker run --rm -v "$PWD":/src -w /src swift:latest swift test
  ```

## How the code is organised

- **`KryCommanderCore`** holds every decision: listing, sorting, filtering, planning operations, conflicts, execution, journal, undo, ZIP, preview parsing, the AI loop. It imports only Foundation. Platform effects it can't do itself (Trash, HTTP, clock) are protocols that the app implements.
- **`KryCommander`** (the app) renders state and maps menu items, keys and clicks to Core calls. Keep logic out of it, so it stays testable.
- Architecture decisions are recorded in [`docs/adr`](docs/adr). If you change one of those decisions, update or add an ADR in the same pull request.

## Rules that keep files safe

These are hard rules; a pull request that breaks one will not be merged.
- Every mutation is planned first and shown for review. No silent file changes.
- Never overwrite in place and never delete permanently: replaced or removed items go to the Trash.
- Every operation is journaled, so it can be undone.
- The AI may only read inside approved folders and only *propose* changes; it never gets write or shell tools.
- No secrets in the repo, logs or settings. API keys live in the Keychain only.

## Pull requests

1. Fork and create a branch from `main`.
2. Keep the change focused; one topic per pull request.
3. Add or update tests in `Tests/KryCommanderCoreTests` for any Core change (Swift Testing: `@Test`, `#expect`).
4. Run `bash scripts/gate.sh` (credential scan, Core build and tests; on Linux inside the Swift image, see the script header), and on a Mac also `./build.sh`, before opening the pull request. Read [`docs/LESSONS.md`](docs/LESSONS.md) first: it lists defects that keep coming back.
5. User-visible text goes through `L("key")` with the key added to both `Resources/en.lproj` and `Resources/cs.lproj`. If you don't speak Czech, add the English text in both and say so in the pull request.
6. Describe what you changed and what you tested. If something could only be checked on one platform, say so.

## Style

- Swift 6 with strict concurrency; no warnings.
- English for code, comments and commit messages. Commit messages: short imperative subject, e.g. `fix(zip): keep symlinks when extracting`.
- No new dependencies without a good reason; the project currently has none.

## License

By contributing you agree that your contribution is licensed under the [MIT License](LICENSE).
