# ADR 0009 — SFTP via the system OpenSSH client; no FTP/FTPS

Status: proposed (1.5). Builds on ADR 0002 / 0008 (system tools as argv-only subprocesses) and ADR 0007 (queue).

## Context
Users want SFTP panes (NAS, servers) without mounting. macOS has no public SSH or SFTP API; Network.framework has TCP/TLS but no SSH. The project has no third-party dependencies. macOS ships OpenSSH (`/usr/bin/ssh`, `sftp`, `ssh-keyscan`, `ssh-keygen`), which already holds the user's keys, agent (with Keychain passphrases), `~/.ssh/config` (aliases, `ProxyJump`, ports, identities) and `known_hosts`, and is patched by OS updates.

## Decision
- **Subprocess, not a library.** Core builds argv, environment and batch text (`SSHCommand`, `SFTPBatch`); the app runs them with `Process`, never through a shell, with absolute tool paths and `--` before the destination.
- **One control master per server.** `ssh -f -N -o ControlMaster=auto -o ControlPersist=60 -o ControlPath=<dir>/%C …` authenticates once; listings and transfers are short `sftp -b -` processes with `ControlMaster=no` over that socket (no new handshake). `ssh -O check` before a job, `ssh -O exit` on disconnect and quit. The socket directory is `~/.ssh/kc` (or `/tmp/kc-<uid>`), `0700`, owner-checked, because the Application Support path has a space and exceeds the 104-byte Unix socket limit once ssh adds `%C` and its temporary suffix.
- **Non-interactive and fixed security options.** `BatchMode=yes`, `PasswordAuthentication=no`, `KbdInteractiveAuthentication=no`, `StrictHostKeyChecking=yes`, `ForwardAgent=no`, `ClearAllForwardings=yes`, `PermitLocalCommand=no`, `ConnectTimeout=10`, `ServerAliveInterval=15`, `ServerAliveCountMax=2` on every call; command-line options override `~/.ssh/config`. Auth = agent or unencrypted keys only; password-only servers get a clear "set up a key" message. The app never sees a secret.
- **Host keys.** Unknown key → the app resolves the real target with `ssh -G` (an alias is not known to `ssh-keyscan`; a `ProxyJump`/`ProxyCommand` cannot be scanned and gets its own error, connect once in Terminal), scans `hostname -p port` (`ssh-keyscan`), shows the `SHA256:` fingerprints and, on Trust, appends exactly those lines, under `HostKeyAlias` or `[hostname]:port`, to its own `known_hosts` in the socket directory (checked together with `~/.ssh/known_hosts`, which the app never writes). Changed key → hard error, no override.
- **The app drives the tree.** The planner lists remote folders itself (`ls -lan`, parsed in Core, fail closed) and issues one `get` / `put` per file in its own process; no `-r`, every remote argument absolute and double-quoted (only `\` and `"` escaped: sftp 10.x treats a glob-escaped name as a different, missing name, see Consequences); names with newline / CR / NUL / ambiguous `\` are refused. Downloads go to staging, pass `SafeExtract.validate` and are published by the existing no-overwrite step (undoable); uploads go to a temporary `.kcpart` name and are renamed (rename never overwrites). Remote changes are journaled for history but not undoable; remote deletes are permanent and need an explicit confirmation.
- **Timeouts.** Connect 20 s wall clock, listing 30 s, transfers bounded by the keep-alive (≈ 30 s on a dead link); SIGTERM then SIGKILL after 2 s; late results ignored. Nothing runs on the main thread.
- **No FTP / FTPS.** Plain FTP sends credentials and data in clear text. FTPS would need an own client on Network.framework (control channel, passive data channels, TLS session reuse, several listing dialects, active/passive NAT problems) plus password storage in the Keychain — the largest and least safe item for the fewest users; macOS dropped its own FTP client. Servers that offer FTP almost always offer SFTP (NAS) or WebDAV (mount via Connect to Server, 1.3).

## Consequences
- Zero dependencies; protocol security, ciphers and key formats come from Apple's OpenSSH and its updates; the user's SSH setup works as in Terminal.
- Behaviour depends on OpenSSH's text output (listing format, stderr messages under `LC_ALL=C`); captured fixtures pin it and a changed format fails closed.
- Quoting was checked against real OpenSSH `sftp` (10.2 and 10.6): the plain double-quoted word addresses `*`, `?`, `[x]` names literally for `ls`, `get`, `put`, `rename`, `mkdir`, `rm` and `rmdir`, and a missing `b?.txt` never matched its sibling `bb.txt`. Backslash-escaping the glob characters (the first draft of this ADR) makes sftp look for a file named with the backslashes. macOS ships its own build: run the opt-in `V15ProbeTests` (see its header) against a Mac and a server before release.
- One process per file: thousands of tiny files transfer slower than a library would; upload progress is per file (no meter without a terminal).
- No password login and no resume of interrupted transfers.

## Rejected
- **libssh2:** the first dependency, plus a crypto backend (OpenSSL / mbedTLS) to build, sign and keep patched; it would not read the user's `~/.ssh/config`, agent or Keychain passphrases without extra code.
- **Pure-Swift SSH libraries (SwiftNIO SSH and similar):** dependencies, and SFTP support needs more third-party code on top.
- **An own SSH implementation:** a security-critical protocol stack is out of proportion for a file manager.
- **macFUSE / sshfs mounts:** a system extension and a dependency; a stalled mount hangs every process touching it.
- **One long-lived interactive `sftp` per pane:** prompt parsing without a terminal is fragile and one stuck command blocks the pane.
- **`StrictHostKeyChecking=accept-new` or writing `~/.ssh/known_hosts`:** trusts an unseen key, or modifies a file the app does not own.
