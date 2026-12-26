# ADR 0014 — Command line

Status: proposed (1.6); placeholder safety revised after review A

## Context
Total Commander users expect a command line under the panes: type a command and it runs in the active folder; type `cd x` and the panel moves. KryCommander already runs user commands (ADR 0012): `UserCommand.expand` expands the placeholders, `/bin/zsh -lc` runs the result as a queue job in its own process group, and the output appears in a sheet.

## Decision
- **One runner.** Everything that is not a plain `cd` goes through the user-command path: `UserCommand.expand` (with unknown `%x` kept literally, so `date +%Y` works), `UserCommand.argv` (`/bin/zsh -lc`), `Job.userCommand` in the queue, `UserCommandProcess.run` (process group, SIGTERM then SIGKILL after 2 s) and the output sheet. No second expander, quoting or spawn code.
- **`cd` in the app.** `CommandLineParser` (Core, pure) recognises exactly one plain `cd`: no argument = home, `-` = Back, or one path, quoted or unquoted, with `~`, `..` and relative forms. The app then moves the active pane. A `cd` the parser can't resolve safely (variables, globs, options, several words) is refused with a message, not spawned. Anything with an unquoted `;`, `&`, `|`, `<`, `>` or parentheses belongs to the shell and never moves the pane.
- **Local only.** An SFTP or archive pane refuses the command line, and `%o` is refused when the other pane is not local.
- **History** lives in `workspace.json` (max 100, no consecutive duplicates, a leading space keeps a line out).
- **Placeholder values never enter the shell text** (both the command line and Settings user commands):
  1. `expand` returns `Expansion(script, values)`. `script` = the preamble `_kc_d=$1 _kc_o=$2 _kc_f=$3 _kc_F=$4; shift 4; _kc_s=("$@")` + the template with references `"${_kc_d}"`, `"${_kc_o}"`, `"${_kc_f}"`, `"${_kc_F}"`, `"${_kc_s[@]}"`. Inside the user's double quotes the reference is emitted without the extra quotes. argv = `/bin/zsh -lc script zsh d o f F s…`, and unused slots are `""`.
  2. A value behind a used placeholder that contains `$`, `` ` ``, `=`, `++` or `--` refuses the run (`unsafeName`). `++`/`--` because zsh arithmetic assigns without `=`: the name `PATH++` in `(( %F ))` sets `PATH=1`. `%s` is copied once into the array `_kc_s` (not `"$@"`, which changes inside functions and after `set`/`shift`). sh and dash have no arrays and are not supported; the app runs zsh and Terminal runs bash.
  3. Inside the user's single quotes a placeholder is kept literally (command line) or is an error (user commands). After an unquoted `$`, after a backslash or inside `${…}` it is an error in both modes.
  4. The blocklist of evaluating contexts (arithmetic, subscripts, `let`) is removed.

## Why the placeholder model changed
Through three review rounds, 1.6 put each value into the script as a single-quoted word and refused placeholders in "evaluating contexts". Every round found another context: the user's own quotes, `$'…'`, `$((…))`, `[[ -eq ]]`, `typeset -i`, `${x:N}`, `\let`, zsh `*(e::)`, unquoted heredocs, and data flow (`n=%F; $((n))`). The last one is invisible in the template, so a blocklist can't be complete. Putting values in argv means the shell never parses a name as code. The remaining hole is that the shell *evaluates the contents of a variable* in arithmetic and similar contexts. That can only run a command through `$(…)`/backticks and only assign through `=`, so refusing those three characters in values closes it, whatever the template looks like.

Probe (scratch harness: real `sh`, `dash`, `bash` 5, `zsh` 5.9, each with `-c` and `-lc`, 30 names incl. `$(touch C1)`, ``a`touch C2`b``, `x[$(touch C3)]`, `a\'$(touch C4)'`, `"$(touch C6)"`, `*(e:touch C7:)`, `x;touch C9`, `touch C10`):

| Model | Review templates (R1–R3 + extras, ~130) | Explicit evaluators (16) | Values byte-identical | 32 common commands |
|---|---|---|---|---|
| Single-quoted values + context blocklist (e46f0b8) | canaries in 38 of the 57 R3 templates | run | yes | expand |
| Positional params only | canaries: `$(("$1"))`, `[[ "$1" -eq 1 ]]`, `typeset -i x="$1"`, `n="$1"; $((n))` (bash; zsh for `typeset -i`) | run | yes | expand |
| Positional params + `$`/`` ` `` rule | 0 canaries | 12 of 16 run (documented) | yes | expand |
| + `=` rule | `PATH=0` next to `0/ls`: assignment blocked (without the rule, `ls` ran `./0/ls` in bash and zsh) | — | — | — |

Further measurements: in the harness, `dash -lc` printed nothing for any name, because the container's `/etc/profile.d/lang.sh` is not POSIX (`Syntax error: redirection unexpected`). That is a container artifact: `dash -c` and the other shells printed every value back byte for byte. `+%Y-%m-"${_kc_d}"` → one word `+%Y-%m-/a b`. `x"${_kc_s[@]}"y` with `s1`, `s 2` → `xs1`, `s 2y`. On Linux (2 MiB `ARG_MAX`), 1.5 MB of argv runs and 3 MB fails with `E2BIG` (exit 126 from the spawning shell). macOS `ARG_MAX` is 1 MiB, so `%s` is capped at 256 KiB of paths in total (`tooManyTargets`) instead of a spawn failure.

## Consequences
- The ADR 0012 exception (not reviewed, not journaled, not undoable) now also covers typed commands; the field's placeholder text says so.
- A template that evaluates the name on purpose (`eval %s`, `sh -c %s`, `xargs sh -c`, `| sh`) still runs the name's text. This is documented, not detected (owner question 16 in the plan).
- Names containing `$`, `` ` ``, `=`, `++` or `--` (`c++`, `Notepad++`, `a--b.txt`) can't be used in a placeholder (e.g. `$RECYCLE.BIN`). The message points to Terminal.
- A saved user command with `'%s'` now fails loudly instead of changing meaning. `printf '%s\n' %s` in the command line works without `%%`.
- In an unquoted heredoc body the emitted quotes are literal text (`"a b"` instead of `'a b'`).
- Interactive programs get no terminal; long or interactive work belongs in Terminal.
- A typed command waits behind a running queue job.

## Rejected
- Spawning a shell to resolve `cd` (`zsh -lc 'cd x && pwd'`): runs profile scripts on every navigation and lets them choose the folder.
- A pty / embedded terminal: a separate product.
- A full shell grammar: only "is this one plain cd" matters.
- A context blocklist, or placeholders allowed only in plain word positions: both are template scans that can't see data flow.
- Refusing every shell-significant character in names: refuses `Report (1).pdf` and `a b.txt`; with values out of the text only `$`, `` ` `` and `=` matter.
- Environment variables for values: inherited by child shells, which evaluate them again.
