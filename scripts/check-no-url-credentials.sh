#!/bin/sh
# Fails when a URL with an embedded password (scheme://user:password@host) appears in tracked files.
# Secret scanners flag these even in tests; build such URLs at run time instead (see NetworkTests.creds).
# Run locally: scripts/check-no-url-credentials.sh   (CI runs it on every push and pull request)
set -eu
cd "$(dirname "$0")/.."
if git grep -nIE '[A-Za-z][A-Za-z0-9+.-]*://[^/[:space:]"'"'"'@]+:[^/[:space:]"'"'"'@]*@' -- . ':!scripts/check-no-url-credentials.sh'; then
    echo "error: URL with embedded credentials found (see above). Build it at run time instead." >&2
    exit 1
fi
echo "ok: no URL credentials in tracked files"
