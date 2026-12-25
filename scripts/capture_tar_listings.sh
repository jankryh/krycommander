#!/bin/bash
# Captures `bsdtar -t -v -f` listings of a small tree in every format into $OUT (default /out).
# Linux libarchive-tools capture (bsdtar 3.8.x); macOS bsdtar 3.5.3 listings still have to be re-captured on a Mac.
set -e
OUT=${OUT:-/out}; W=$(mktemp -d); cd "$W"
export LC_ALL=C.UTF-8   # LC_ALL=C makes bsdtar skip non-ASCII names in 7z and xar (exit 1)
mkdir -p tree/dir tree/sub
printf 'hello\n' > tree/dir/hello.txt
printf 'czech\n' > "tree/příloha.txt"
printf 'space\n' > "tree/with space.txt"
printf 'x' > tree/sub/-dash.txt
ln -s dir/hello.txt tree/link
touch -d '2020-01-02 03:04:05' tree/dir/hello.txt "tree/příloha.txt"
touch -d '2026-12-20 10:30:00' "tree/with space.txt" tree/sub/-dash.txt
touch -h -d '2020-01-02 03:04:05' tree/link
touch -d '2020-01-02 03:04:05' tree/dir tree/sub tree
bsdtar --version > "$OUT/VERSION.txt"
bsdtar -c -J -f arc.tar.xz -C tree .
bsdtar -c --format 7zip -f arc.7z -C tree .
bsdtar -c --format iso9660 -f arc.iso -C tree .
bsdtar -c --format newc -f arc.cpio -C tree .
bsdtar -c --format xar -f arc.xar -C tree .
bsdtar -c -z -f arc.tar.gz -C tree .
# extras: owner name with a space, hard link, FIFO
ln tree/dir/hello.txt tree/hard; mkfifo tree/fifo; touch -d '2020-01-02 03:04:05' tree/fifo
bsdtar -c --uname "Domain Users" --gname "Domain Users" -f arc-extras.tar -C tree .
for f in arc.* arc-extras.tar; do bsdtar -t -v -f "$f" > "$OUT/${f}.txt" || echo "FAILED $f" >> "$OUT/FAILED.txt"; done
ls -la "$OUT"
