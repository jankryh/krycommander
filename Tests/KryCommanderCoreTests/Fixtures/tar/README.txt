Fixtures in this folder are `tar -t -v -f` listings used by `TarListingTests`.

Captured (real output, `bsdtar 3.8.5 / libarchive 3.8.5` on Linux, `LC_ALL=C.UTF-8`, script `scripts/capture_tar_listings.sh`):
`list-7z.txt`, `list-cpio.txt`, `list-iso.txt`, `list-tar.gz.txt`, `list-tar.xz.txt`, `list-xar.txt`, `extras.tar.txt`
(`extras.tar.txt` = tar with owner "Domain Users", a hard link, a FIFO).

Written by hand from the documented format, NOT captured from any tar:
`synthetic-rar.txt` (no RAR creator available), `synthetic-evil.txt` (hostile names), `synthetic-year.txt` (both date styles, devices).

Still to capture on a Mac with the system `/usr/bin/tar` (bsdtar 3.5.3): every file above, and a real RAR.
Differences to look for: owner/group column widths, the date format of recent files, how `LC_ALL=C` prints non-ASCII names in 7z and xar.
