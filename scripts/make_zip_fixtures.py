"""Generates the committed ZIP fixtures (run once; outputs are checked in)."""
import zipfile, struct, os
out = os.path.join(os.path.dirname(__file__), "..", "Tests", "KryCommanderCoreTests", "Fixtures")
FIXED = (2020, 1, 1, 0, 0, 0)

def zi(name, method, flag_utf8=True):
    i = zipfile.ZipInfo(name, FIXED); i.compress_type = method; i.external_attr = 0o644 << 16
    return i

with zipfile.ZipFile(f"{out}/deflate.zip", "w") as z:
    z.writestr(zi("docs/", zipfile.ZIP_STORED), "")
    z.writestr(zi("docs/readme.txt", zipfile.ZIP_DEFLATED), "hello hello hello hello\n" * 20)
    z.writestr(zi("příloha.txt", zipfile.ZIP_DEFLATED), "utf8 name\n")
with zipfile.ZipFile(f"{out}/store.zip", "w") as z:
    z.writestr(zi("a.txt", zipfile.ZIP_STORED), "stored")
    z.writestr(zi("../evil.txt", zipfile.ZIP_STORED), "x")
    z.writestr(zi("/abs.txt", zipfile.ZIP_STORED), "x")
# CP437 name: byte 0x82 = é, flag bit 11 cleared (python always sets it for non-ASCII, so patch the bytes)
with zipfile.ZipFile(f"{out}/cp437.zip", "w") as z:
    z.writestr(zi("cafX.txt", zipfile.ZIP_STORED), "x")
raw = open(f"{out}/cp437.zip", "rb").read().replace(b"cafX.txt", b"caf\x82.txt")
open(f"{out}/cp437.zip", "wb").write(raw)
# encrypted flag: set bit 0 in both headers (content is irrelevant, the reader does not decompress)
with zipfile.ZipFile(f"{out}/plain.zip", "w") as z:
    z.writestr(zi("secret.txt", zipfile.ZIP_STORED), "x")
d = bytearray(open(f"{out}/plain.zip", "rb").read())
for sig in (b"PK\x03\x04", b"PK\x01\x02"):
    off = d.find(sig); fl = 6 if sig == b"PK\x03\x04" else 8
    d[off + fl] |= 1
open(f"{out}/encrypted.zip", "wb").write(d)
os.remove(f"{out}/plain.zip")
# ZIP64: EOCD with 0xFFFFFFFF entries marker + zip64 locator before it
z64 = bytearray(open(f"{out}/store.zip", "rb").read())
e = z64.rfind(b"PK\x05\x06")
z64[e + 10:e + 12] = b"\xff\xff"
open(f"{out}/zip64.zip", "wb").write(z64)
# corrupt: truncated central directory offset
bad = bytearray(open(f"{out}/store.zip", "rb").read())
e = bad.rfind(b"PK\x05\x06")
bad[e + 16:e + 20] = struct.pack("<I", 0x7FFFFFF0)
open(f"{out}/corrupt.zip", "wb").write(bad)
print(sorted(os.listdir(out)))
# "plus.zip" = safe.zip plus z.txt (stands in for the result of `zip -r` in executor tests)
with zipfile.ZipFile(f"{out}/plus.zip", "w") as z:
    z.writestr(zi("a.txt", zipfile.ZIP_STORED), "stored")
    z.writestr(zi("dir/b.txt", zipfile.ZIP_DEFLATED), "bee")
    z.writestr(zi("z.txt", zipfile.ZIP_STORED), "Z")
with zipfile.ZipFile(f"{out}/safe.zip", "w") as z:
    z.writestr(zi("a.txt", zipfile.ZIP_STORED), "stored")
    z.writestr(zi("dir/b.txt", zipfile.ZIP_DEFLATED), "bee")
# unsafe members: symlink (create_system 3, S_IFLNK) + a member below it (zip-slip), leading "-"
with zipfile.ZipFile(f"{out}/symlink.zip", "w") as z:
    z.writestr(zi("ok.txt", zipfile.ZIP_STORED), "ok")
    l = zi("link", zipfile.ZIP_STORED); l.create_system = 3; l.external_attr = 0o120777 << 16
    z.writestr(l, "/etc")
    z.writestr(zi("link/pwned.txt", zipfile.ZIP_STORED), "x")
    z.writestr(zi("-o", zipfile.ZIP_STORED), "x")
# NUL in a member name (patched bytes: python refuses to write it)
with zipfile.ZipFile(f"{out}/nul.zip", "w") as z:
    z.writestr(zi("ok.txt", zipfile.ZIP_STORED), "ok")
    z.writestr(zi("nXl.txt", zipfile.ZIP_STORED), "x")
raw = open(f"{out}/nul.zip", "rb").read().replace(b"nXl.txt", b"n\x00l.txt")
open(f"{out}/nul.zip", "wb").write(raw)
