# ADR 0012 — User shell commands

Status: proposed (1.4)

## Context
Power users want their own one-liners on a key or in the palette (Total Commander's user commands), with the cursor file, marked files and both pane folders filled in. ADR 0003 requires every file operation to go through planner, review, executor and journal.

## Decision
- **Template + placeholders.** `UserCommand { id, name, template, runInTerminal }`. Placeholders: `%f` cursor path, `%F` cursor name, `%s` marked items (cursor item when none), `%d` current folder, `%o` other pane folder, `%%` literal. Every substituted value is one POSIX single-quoted word (`LaunchCommand.shellQuote`); the template text itself is the user's shell code and is not touched. An unknown placeholder or a missing target is an error before anything runs.
- **Run.** `/bin/zsh -lc <expanded>` with the current folder as working directory, as a job in the background queue (ADR 0007) so the window stays responsive and Operations shows it; Cancel sends SIGTERM, then SIGKILL after 2 s. stdout and stderr (first 1 MiB) and the exit code are shown in a sheet. "Run in Terminal" writes a `.command` script (`cd '<dir>' || exit 1` + the expanded command) like the 1.2 launchers and opens Terminal.
- **Outside the planner and journal.** A shell command's effects cannot be known in advance, so it is not reviewed, not journaled and not undoable. Settings → Commands says so in one line. The pane refreshes when the job ends.
- **Registry.** User commands join the palette (`user.<uuid>`, title = their name) and can be bound like built-ins (ADR 0011).

## Consequences
- The rule "every file operation is reviewed and undoable" now has one explicit, user-authored exception.
- A long command occupies the sequential queue; "Run in Terminal" is the way for long-running tools.

## Rejected
- Parsing commands into planner operations: impossible for arbitrary shell code; partial support would mislead.
- Running outside the queue: a command and a queued copy could race on the same files (the reason for ADR 0007).
- `sh` instead of `zsh -lc`: users expect their login shell's `PATH` (Homebrew, etc.).
- Double-quoting substitutions: `$`, backticks and `\` would still expand.
