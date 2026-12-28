# Lessons

Rules derived from defects that were found in review or QA and then fixed. Read this before planning or
changing code; add a rule when a fix is accepted. Format: what broke → the rule → how it is checked.

## File identity and paths
- **APFS is usually case-insensitive.** Copying `A` onto `a` was treated as two files and lost data;
  self-copy and "destination inside source" checks compared path strings. Rule: compare file identity
  (device + inode) or case-folded paths, never raw strings. Check: a Core test with names that differ
  only in case, for every planner path that compares locations.
- **Self-copy is a real case.** Copying a folder into its own parent or onto itself must ask or rename,
  never merge or replace. Check: Planner tests for same-path and parent-path targets.

## Shell and external tools
- **Never expand user-controlled text into shell source.** Placeholder expansion kept reopening in review
  (quotes, `$'..'`, arithmetic, `[[ -v ]]`, combining marks); the fix that held was removing the
  feature. Rule: pass values as argv, never build a shell string. Check: no `sh -c` with interpolated
  values in Core.
- **Repo config can execute code.** Running `git` in a browsed folder may run its configured commands.
  Rule: neutralise repo config (and check the git version the method needs, e.g. `GIT_CONFIG_COUNT`
  needs git 2.31+). Check: a test repo with a malicious config.

## Bounds and threads
- **Every user-supplied pattern needs a budget.** Regex search hit ReDoS; diffs and large files had no
  work bound. Rule: a cancel path plus a size/step budget for regex, diff and scans; a literal search
  must never be dropped by a regex deadline. Check: a pathological pattern test that finishes fast.
- **No file system work or sorting on the main thread.** Rule: do it in the background and adopt the
  result only if its generation is still current. Check: a stale-result test (start load, start sort,
  the newer one wins).

## Tests
- **No wall-clock assertions.** A fixed sleep followed by an assert is flaky on a busy runner. Rule: wait
  for a signal from the fake (callback, continuation), not for time.
- **Tests must catch the bug.** Mutate the guard (flip the condition, remove the loop); a suite that still
  passes is a finding.
