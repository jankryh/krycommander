# ADR 0014 — Command line

Status: proposed (1.6); placeholders removed from the command line by owner decision

## Context
Total Commander users expect a command line under the panes: type a command and it runs in the active folder; type `cd x` and the panel moves. KryCommander already runs user commands (ADR 0012): `/bin/zsh -lc` runs the text as a queue job in its own process group, and the output appears in a sheet.

## Decision
- **No placeholders on the command line (owner decision).** The bar runs exactly the typed text: `["/bin/zsh", "-lc", text]` (`CommandLineParser.argv`), in the active pane's folder, through the user-command runner (`Job.userCommand`, `UserCommandProcess.run`: own process group, SIGTERM then SIGKILL after 2 s, output cap) and the output sheet. There is no expansion: `%s %f %F %d %o` mean nothing and a literal `%` stays literal. No file name enters the command text; the residual risk is what the user types.
- **Settings user commands are unchanged from 1.5** (`UserCommand.swift` and its tests are identical to 1.4/1.5). Inserting the name under the cursor (Ctrl+Return) is a later release.
- **`cd` in the app.** `CommandLineParser` (Core, pure) recognises exactly one plain `cd`: no argument = home, `-` = Back, or one path, quoted or unquoted, with `~`, `..` and relative forms. The app then moves the active pane. A `cd` the parser can't resolve safely (variables, globs, options, several words) is refused with a message, not spawned. Anything with an unquoted `;`, `&`, `|`, `<`, `>` or parentheses belongs to the shell and never moves the pane.
- **Local only.** An SFTP or archive pane refuses the command line.
- **History** lives in `workspace.json` (max 100, no consecutive duplicates, a leading space keeps a line out).

## Why there is no expansion
Three review rounds and a re-review tried to put file names safely into zsh text: single-quoted values with a context blocklist, then positional parameters with a value rule. Every round found another way a name is evaluated as code (the user's own quotes, `$'…'`, `$((…))`, `[[ -eq ]]`, `typeset -i`, `${x:N}`, `let`, `*(e::)`, heredocs, data flow like `n=%F; $((n))`, and `++`/`--` assignment in arithmetic). A blocklist can't see data flow, and a value rule refuses real names (`c++`). Safe expansion is not achievable within 1.6, so the owner chose to drop placeholders from the command line instead of shipping a partial guarantee.

## Consequences
- The ADR 0012 exception (not reviewed, not journaled, not undoable) also covers typed commands.
- `date +%Y-%m-%d` and `git log --format='%s'` run as typed.
- Interactive programs get no terminal; long or interactive work belongs in Terminal.
- A typed command waits behind a running queue job.

## Rejected
- Spawning a shell to resolve `cd` (`zsh -lc 'cd x && pwd'`): runs profile scripts on every navigation and lets them choose the folder.
- A pty / embedded terminal: a separate product.
- A full shell grammar: only "is this one plain cd" matters.
- A context blocklist, or placeholders allowed only in plain word positions: both are template scans that can't see data flow.
- Refusing every shell-significant character in names: refuses `Report (1).pdf` and `a b.txt`; with values out of the text only `$`, `` ` `` and `=` matter.
- Environment variables for values: inherited by child shells, which evaluate them again.
