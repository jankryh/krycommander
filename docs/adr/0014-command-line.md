# ADR 0014 — Command line

Status: proposed (1.6)

## Context
Total Commander users expect a command line under the panes: type a command, it runs in the active folder; type `cd x`, the panel moves. KryCommander already runs user commands (ADR 0012): placeholders expanded by `UserCommand.expand` into single-quoted words, `/bin/zsh -lc` as a queue job in its own process group, output in a sheet.

## Decision
- **One runner.** Everything that is not a plain `cd` goes through the user-command path unchanged: `UserCommand.expand` (with unknown `%x` kept literally, so `date +%Y` works), `UserCommand.argv` (`/bin/zsh -lc`), `Job.userCommand` in the queue, `UserCommandProcess.run` (process group, SIGTERM then SIGKILL after 2 s), the output sheet. No second expander, quoting or spawn code.
- **`cd` in the app.** `CommandLineParser` (Core, pure) recognises exactly one plain `cd` (no argument = home, `-` = Back, one unquoted-or-quoted path with `~`, `..` and relative forms) and the app moves the active pane; a `cd` the parser cannot resolve safely (variables, globs, options, several words) is refused with a message, not spawned. Anything with an unquoted `;`, `&`, `|`, `<`, `>` or parentheses is the shell's and never moves the pane.
- **Local only.** An SFTP or archive pane refuses the command line; `%o` is refused when the other pane is not local.
- **History** lives in `workspace.json` (max 100, no consecutive duplicates, a leading space keeps a line out).

## Consequences
- The ADR 0012 exception (not reviewed, not journaled, not undoable) now also covers typed commands; the field's placeholder text says so.
- Interactive programs get no terminal; long or interactive work belongs in Terminal.
- A typed command waits behind a running queue job.

## Rejected
- Spawning a shell to resolve `cd` (`zsh -lc 'cd x && pwd'`): runs profile scripts on every navigation and lets them choose the folder.
- A pty / embedded terminal: a separate product.
- A full shell grammar: only "is this one plain cd" matters.
