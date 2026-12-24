import Foundation

/// POSIX sh run detached after the app quits. Everything arrives as arguments, nothing is interpolated into the text:
/// `sh helper <pid> <target> <staged> <backup> <verifier> [timeout_s=120] [opener=/usr/bin/open]`.
/// Waits for `pid` to exit (gives up after the timeout, touching nothing), swaps `staged` in for `target`, checks it with
/// `<verifier> --verify --deep --strict <target>`, and rolls back to the backup on any failure. Never touches quarantine.
public enum UpdateHelperScript {
    public static let source = #"""
    pid=$1; target=$2; staged=$3; backup=$4; verifier=$5; timeout=${6:-120}; opener=${7:-/usr/bin/open}
    i=0
    while kill -0 "$pid" 2>/dev/null; do
        i=$((i + 1))
        [ "$i" -gt "$timeout" ] && exit 2
        sleep 1
    done
    [ -d "$staged" ] && [ -d "$target" ] || exit 3
    rm -rf "$backup" "$backup.failed"
    mv "$target" "$backup" || exit 4
    if mv "$staged" "$target" && "$verifier" --verify --deep --strict "$target"; then
        rm -rf "$backup"
        "$opener" "$target"
        exit 0
    fi
    [ -e "$target" ] && mv "$target" "$backup.failed"
    mv "$backup" "$target"
    "$opener" "$target"
    exit 5
    """#
}
