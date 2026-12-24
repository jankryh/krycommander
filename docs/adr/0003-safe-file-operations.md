# ADR 0003 — Safe file operations, journal and undo

Status: accepted

## Decision
1. Every mutation is an immutable `OperationPlan` shown for review; changing the conflict
   policy builds a new plan. New folder / rename: submitting the name is the approval.
2. Plans carry `FileMark` (device, inode, size, mtime) of sources and conflicting
   destinations; the executor re-checks them before each top-level item.
3. Never overwrite in place: only create-exclusive APIs (`copyItem`, `moveItem`,
   `createDirectory`); replacement sends the old item to the Trash first. No `removeItem`
   on planned paths; no permanent delete anywhere.
4. Append-only JSONL journal (start / effect / end lines) in Application Support, pruned to
   1,000 operations. Missing `end` = interrupted; undo trusts only recorded effects.
5. Undo is a new reviewed plan (inverse of recorded effects), validated against current marks,
   journaled with `undoOf`, not itself undoable. Trash restore uses the URL `NSWorkspace.recycle`
   returned.

## Rejected
A Windows-style journal (claims, 16 MiB records, staging, Recycle Bin enumeration):
built for adversarial Windows edge cases; too heavy here. SQLite: unnecessary for ≤ 1,000 ops.

## Known limit: effect journaled after it happens
Executor and ZipExecutor record an effect right after it occurs ("as it happens"). A crash between the effect and its record leaves an unjournaled effect, which undo cannot see. Accepted; a torn last journal line is repaired on open.
