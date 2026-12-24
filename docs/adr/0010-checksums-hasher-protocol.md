# ADR 0010 — Checksums behind a hasher protocol

Status: proposed (1.4)

## Context
1.4 adds Calculate Checksum (SHA-256 default, SHA-1, MD5) and Verify Checksum File. All logic lives in `KryCommanderCore` (Foundation only, tested on Linux). Foundation has no hash API, CryptoKit and CommonCrypto exist only on Apple platforms, and the project takes no dependencies (swift-crypto is not allowed).

## Decision
- **Protocol in Core.** `protocol DigestHasher { mutating func update(_ bytes: UnsafeRawBufferPointer); mutating func finalize() -> [UInt8] }` and `protocol DigestProvider: Sendable { func hasher(_ algorithm: ChecksumAlgorithm) throws(CoreError) -> any DigestHasher }`. `Checksum.compute`, `ChecksumVerify.run` and nothing else in Core take a provider; they stream the file in 1 MiB chunks, check cancellation per chunk and never open an iCloud placeholder (ADR 0013).
- **App: CryptoKit.** The app's `CryptoKitDigestProvider` wraps `SHA256`, `Insecure.SHA1` and `Insecure.MD5` (about 30 lines, the only file that imports CryptoKit).
- **Core: a portable SHA-256.** `PortableSHA256` (FIPS 180-4, about 100 lines) is the default provider in Core, so Linux tests and any Core caller without the app get real SHA-256. It is checked against the NIST vectors (`""`, `"abc"`, the 448-bit message, 1,000,000 × `a`), chunk-split equality, and — when `swift test` runs on a Mac where CryptoKit can be imported — against CryptoKit on random data.
- **No SHA-1/MD5 in Core.** The portable provider throws `CoreError.unsupported` for them; Core tests use a fake provider for those code paths. They are legacy, offered only to verify existing files.
- **Output.** Lowercase hex; sums files in the GNU format `hex␠␠relative/path`; parsing also accepts `hex *path` and the BSD `ALGO (path) = hex` form.

## Consequences
- One Core code path for every algorithm; the app chooses the implementation.
- The portable SHA-256 is slower than CryptoKit; it is used only on Linux and in tests, so its speed does not matter.
- Writing a `.sha256` file is a normal reviewed, journaled, undoable copy of a staged text file (ADR 0003).

## Rejected
- swift-crypto: a dependency.
- CommonCrypto via a module map: Apple-only, so Core would not build on Linux.
- Pure-Swift SHA-1/MD5 in Core: more code to own for legacy algorithms the Mac app gets from CryptoKit.
- Calling `shasum` / `md5` as a process: slower to start per file, output parsing, no progress inside a file.
