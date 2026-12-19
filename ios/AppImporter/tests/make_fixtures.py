import os, struct, sys, zipfile, random

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
random.seed(7)

def zinfo(name, mode, host_unix=True, ctype=zipfile.ZIP_DEFLATED):
    zi = zipfile.ZipInfo(name, date_time=(2026, 12, 18, 12, 0, 0))
    zi.compress_type = ctype
    zi.create_system = 3 if host_unix else 0
    zi.external_attr = (mode << 16)
    return zi

big = bytes(random.getrandbits(8) for _ in range(256)) * 80000  # ~20 MB, compressible
with zipfile.ZipFile(f"{out}/good.zip", "w") as z:
    d = zinfo("Payload/Test.app/", 0o40755); d.external_attr |= 0x10; z.writestr(d, b"")
    z.writestr(zinfo("Payload/Test.app/Info.plist", 0o644), b"<plist>hello</plist>" * 100)
    z.writestr(zinfo("Payload/Test.app/Test", 0o755, ctype=zipfile.ZIP_STORED), b"\x00binary\x01" * 1000)
    z.writestr(zinfo("Payload/Test.app/Big.bin", 0o644), big)
    z.writestr(zinfo("Payload/Test.app/Link", 0o120777, ctype=zipfile.ZIP_STORED), b"Info.plist")
    z.writestr(zinfo("__MACOSX/junk", 0o644), b"ignore me")
    z.writestr(zinfo("Payload/Test.app/caf\u00e9.txt", 0o644), "caf\u00e9".encode())
    z.writestr(zinfo("Payload/Test.app/empty.txt", 0o644), b"")

for name, entries in {
    "evil_dotdot.zip": [("../evil.txt", 0o644, b"x")],
    "evil_abs.zip": [("/abs.txt", 0o644, b"x")],
    "evil_mid.zip": [("a/../../b.txt", 0o644, b"x")],
    "evil_link.zip": [("link", 0o120777, b"/etc")],
    "evil_linkdots.zip": [("link", 0o120777, b"../../etc")],
}.items():
    with zipfile.ZipFile(f"{out}/{name}", "w") as z:
        for n, m, data in entries:
            z.writestr(zinfo(n, m, ctype=zipfile.ZIP_STORED), data)

raw = open(f"{out}/good.zip", "rb").read()
open(f"{out}/trunc.zip", "wb").write(raw[:-1000])
# flip a byte in the middle of the big file's compressed data
mid = len(raw) // 2
bad = bytearray(raw); bad[mid] ^= 0xFF
open(f"{out}/corrupt.zip", "wb").write(bytes(bad))
open(f"{out}/notzip.bin", "wb").write(b"hello world" * 100)

# ---- Mach-O fixtures
def be(*v): return b"".join(struct.pack(">I", x) for x in v)

def macho(cputype, filetype=2, cryptid=None, entitlements=None):
    cmds = b""
    n = 0
    if cryptid is not None:
        cmds += struct.pack("<IIIIII", 0x2c, 24, 0x4000, 0x1000, cryptid, 0); n += 1
    sig = b""
    if entitlements is not None:
        xml = entitlements.encode()
        ent = be(0xfade7171, 8 + len(xml)) + xml
        header = be(0xfade0cc0, 12 + 8 + len(ent), 1) + be(5, 12 + 8)  # slot 5 = entitlements
        sig = header + ent
    sigoff = 32 + 24 * (cryptid is not None) + 16 * (entitlements is not None)
    if entitlements is not None:
        cmds += struct.pack("<IIII", 0x1d, 16, sigoff + 0, len(sig)); n += 1
    hdr = struct.pack("<IIIIIIII", 0xfeedfacf, cputype, 0, filetype, n, len(cmds), 0, 0)
    body = hdr + cmds
    body += b"\x00" * (sigoff - len(body))
    return body + sig

ARM64, X86_64 = 0x0100000c, 0x01000007
ENT = '<?xml version="1.0"?><plist version="1.0"><dict><key>get-task-allow</key><true/><key>com.apple.developer.team-identifier</key><string>ABCDE12345</string></dict></plist>'
open(f"{out}/arm_enc.macho", "wb").write(macho(ARM64, cryptid=1, entitlements=ENT))
open(f"{out}/arm_plain.macho", "wb").write(macho(ARM64, cryptid=0, entitlements=ENT))
open(f"{out}/arm_dylib.macho", "wb").write(macho(ARM64, filetype=6))
open(f"{out}/x86.macho", "wb").write(macho(X86_64))

a = macho(X86_64); b = macho(ARM64, cryptid=0, entitlements=ENT)
off_a = 0x1000; off_b = 0x1000 + ((len(a) + 0xfff) // 0x1000) * 0x1000
fat = be(0xcafebabe, 2) + be(X86_64 & 0xffffff | 0x01000000, 3, off_a, len(a), 12) + be(ARM64, 0, off_b, len(b), 12)
fat = fat.ljust(off_a, b"\x00") + a
fat = fat.ljust(off_b, b"\x00") + b
open(f"{out}/fat.macho", "wb").write(fat)
open(f"{out}/text.macho", "wb").write(b"#!/bin/sh\necho hi\n")
print("fixtures ok")
