# ADR 0007 — Background operation queue

Status: proposed (1.3)

## Context
Up to 1.2 one reviewed plan runs at a time, a second one is refused, and progress lives only in the status line. Large copies, archive extraction, folder sync and batch renames need to run in the background while the window stays usable, with pause, cancel, per-item failures and retry. ADR 0003 (review, Trash only, journal, undo) must still hold.

## Decision
- **One global queue, sequential.** Core `actor JobQueue` holds the jobs of the session in FIFO order and runs **one at a time**. Copy, move, Trash, archive create/extract, batch rename, sync and undo all go through it, so two jobs never touch the same files at once. Rename of one item and New Folder stay immediate (they are one syscall).
- **Off the main thread.** A job is an `async` closure started from the queue actor in a non-main task. The app's `OperationsController` only enqueues reviewed plans and observes `JobSnapshot`s; progress reaches the main actor throttled to about 10 updates per second. No file system call on a planned path runs on the main thread.
- **Plans are reviewed when they are enqueued, re-checked when they run.** The plan keeps its `FileMark`s; if a queued job's sources changed by the time it runs, the executor's existing re-check fails that item (not the whole job).
- **Checkpoints.** The executor checks `Task.isCancelled` and awaits a `PauseGate` before each file and in the file copier's progress callback. Pause and cancel therefore take effect within one copier callback (about 1 MiB) or at the next file.
- **File copy behind a protocol.** Core gains `protocol FileCopier` (copy one file, report bytes, can stop). Core's default uses `FileManager.copyItem` (Linux, tests). The app implements it with `copyfile(3)` and `COPYFILE_ALL | COPYFILE_EXCL` plus a progress callback (metadata kept, create-exclusive, stoppable). From 1.4 a copy within one APFS volume passes `COPYFILE_CLONE` (best effort, falls back to a normal copy).
- **Cancel = stop, keep what is done.** Effects are journaled as they happen (ADR 0003). A cancelled job ends with status `cancelled`; everything it recorded stays undoable (`UndoPlanner` already ignores the status). A file cancelled half-way was created exclusively by the job, so it goes to the Trash and is not journaled as created; the outcome lists it as partial. A cross-volume move cancelled inside a group never trashes sources that were not copied.
- **Failures do not stop the job.** A failing item (re-check, I/O, Trash refusal) is recorded as an `ItemFailure` (node + `CoreError`) and the job continues. A move leaves the failed item's source in place. When the job ends, the Operations panel offers per failure **Retry** (runs `OperationPlan.retrying(_:)` — the same reviewed nodes, already-created parent folders as merge — as a new job, marks re-checked again, no second review) and **Skip** (dismiss).
- **Journal per job.** One plan = one journal operation as today. A sync job runs up to three plans tied by one `batchID` and is undone as a batch (the mechanism used for AI proposals).
- **Session list.** Finished jobs (completed, cancelled, failed, completed with failures) stay in the queue's list until relaunch, capped at 200. The queue itself is not persisted; the journal is the durable record.
- **Quit.** With running or queued jobs the app asks; confirming cancels them and waits up to 5 s for the journal `end` lines. A missing `end` is already treated as interrupted.

## Consequences
- The window never blocks on file work; a sleeping network volume can stall a job but not the UI.
- Sequential order makes later plans see the results of earlier ones; the cost is no parallel copies (open for later).
- Pause cannot stop inside a single `copyItem` call on Linux; on macOS `copyfile` stops within one callback.

## Rejected
- Per-pane queues or parallel jobs by default: two jobs could race on the same folder; sequential is what users expect from a commander queue.
- Copying in Core with `FileHandle` chunks: loses extended attributes, ACLs, tags and resource forks.
- Asking about each failure while the job waits: a job left unattended would stall the whole queue.
- Deleting the half-written file on cancel: no permanent delete anywhere (ADR 0003).
