#!/usr/bin/env bash
# The one deterministic gate for Core: run it before opening or updating a pull request.
# It runs the same checks as CI (credential scan, Core build + tests). On Linux, run it in the Swift image:
#   podman run --rm -v "$PWD":/src:Z -w /src docker.io/library/swift:latest bash scripts/gate.sh
# Optional: GATE_SCOPE=<file with one glob per line> fails if the branch touches files outside it.
# The AppKit app is not covered here: on a Mac, also run ./build.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

step() { echo "== gate: $*"; }

if [ -n "${GATE_SCOPE:-}" ]; then
  step "scope ($GATE_SCOPE)"
  base=$(git merge-base origin/main HEAD)
  bad=0
  while IFS= read -r f; do
    ok=0
    while IFS= read -r pat; do
      [ -z "$pat" ] && continue
      # shellcheck disable=SC2053 # glob match is the point
      [[ "$f" == $pat ]] && { ok=1; break; }
    done < "$GATE_SCOPE"
    [ "$ok" = 1 ] || { echo "out of scope: $f"; bad=1; }
  done < <(git diff --name-only "$base"...HEAD)
  [ "$bad" = 0 ] || { echo "gate: FAIL (files outside scope)"; exit 1; }
fi

step credentials; sh scripts/check-no-url-credentials.sh
step build;       swift build --build-tests
step test;        swift test --skip-build
echo "gate: PASS"
