# ADR 0006 — In-app updates from GitHub Releases

Status: accepted (1.2)

## Decision
- The app checks `api.github.com/repos/jankryh/krycommander/releases/latest` about 15 s after launch and then every 24 h (Settings toggle, default on), plus KryCommander → Check for Updates….
- Every release DMG has a detached Ed25519 signature `<dmg>.sig` (one base64 line, made after notarization and stapling). The public key ships in the bundle (`update_public_key.txt`); the private key exists only in the owner's login Keychain, never in the repo or CI. Tooling: `Tools/sign_update.swift`.
- Install is fail-closed and in this order: signature over the DMG bytes before mounting, read-only mount, bundle id, strictly newer version (short version and build), `codesign --verify --deep --strict`, same Team ID as the running app, `spctl` assessment, staged copy re-verified, then a helper swaps `/Applications/KryCommander.app` after the app quits and rolls back on any failure.
- Decisions live in Core (`Sources/KryCommanderCore/Update`, tested on Linux); the app only performs the effects (network, CryptoKit, `hdiutil`, `codesign`, `spctl`).
- No privilege escalation, no quarantine removal, no "install anyway" when a check fails.
- `BUILD_NUMBER` must increase with every release (anti-downgrade compares it).

## Key rotation
A new key is introduced by a release signed with the old key that ships the new public key. If the private key is lost, users update manually once from the release page.

## Rejected
Sparkle (a dependency); codesign and notarization alone (a Developer ID compromise would be enough); a privileged helper or admin prompt; stripping quarantine.
