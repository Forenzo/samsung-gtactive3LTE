#!/usr/bin/env python3
"""Read-only Samsung ECT directory, DVFS and MINLOCK decoder.

Layout reference: LineageOS/android_kernel_samsung_exynos9810, lineage-20
drivers/soc/samsung/ect_parser.c and include/soc/samsung/ect_parser.h.
All frequencies and flags are raw table values. No clock or register access.
"""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import sys


class Reader:
    def __init__(self, data, name):
        self.data = memoryview(data)
        self.name = name
        self.pos = 0

    def check(self, condition, message):
        if not condition:
            raise ValueError(f"{self.name} +0x{self.pos:x}: {message}")

    def take(self, n):
        self.check(0 <= n <= len(self.data) - self.pos, f"out of range ({n} bytes)")
        self.pos += n
        return self.data[self.pos-n:self.pos]

    def word(self, signed=False):
        return struct.unpack("<i" if signed else "<I", self.take(4))[0]

    def tag(self):
        return bytes(self.take(4)).decode("ascii", "backslashreplace")

    def string(self):
        n = self.word()
        buf = self.take((n + 4) & ~3)
        self.check(buf[n] == 0, "missing string terminator")
        raw = bytes(buf[:n])
        self.check(all(32 <= c < 127 for c in raw), "non-printable string")
        return raw.decode("ascii")

    def directory(self):
        count = self.word()
        self.check(count <= (len(self.data)-self.pos)//12, "invalid directory count")
        offsets = {}
        for _ in range(count):
            name = self.string()
            self.check(name and name not in offsets, f"empty or duplicate name {name!r}")
            offsets[name] = self.word()
        order = sorted((off, name) for name, off in offsets.items())
        parts = {}
        for i, (off, name) in enumerate(order):
            end = order[i+1][0] if i+1 < count else len(self.data)
            self.check(self.pos <= off < end <= len(self.data) and off % 4 == 0,
                       f"invalid offset for {name} at 0x{off:x}")
            parts[name] = Reader(self.data[off:end], self.name + "/" + name)
        return parts


def dvfs(r, version):
    high, low = r.word(), r.word()
    boot, resume = (r.word(True), r.word(True)) if version >= 2 else (-1, -1)
    mode = r.word() if version >= 3 else 1
    nc, nl = r.word(), r.word()
    r.check(mode in (1, 2), f"unsupported clock mode {mode}")
    r.check(4*nc + 8*nl + 4*nc*nl <= len(r.data)-r.pos, "invalid DVFS dimensions")
    clocks = [r.string() if mode == 1 else hex(r.word()) for _ in range(nc)]
    levels = list(struct.iter_unpack("<Ii", r.take(8*nl)))
    values = list(struct.iter_unpack("<I", r.take(4*nc*nl)))
    warnings = []
    if low > high:
        warnings.append("min exceeds max")
    if any(flag not in (0, 1) for _, flag in levels):
        warnings.append("non-boolean level flags")
    for label, idx in (("boot", boot), ("resume", resume)):
        if idx != -1 and not 0 <= idx < nl:
            warnings.append(f"{label} index {idx} outside level array")
    return dict(max_raw=high, min_raw=low, boot_index=boot, resume_index=resume,
                clock_mode=mode, clocks=clocks, levels=levels,
                clock_values_flat=[x[0] for x in values], warnings=warnings)


def decode(data):
    r = Reader(data, "ECT")
    r.check(r.tag() == "PARA", "expected PARA")
    version, size = r.tag(), r.word()
    r.check(16 <= size <= len(data), f"invalid declared size {size}")
    r.data = r.data[:size]
    blocks = r.directory()
    result = dict(sha256=hashlib.sha256(data).hexdigest(), version=version,
                  declared_size=size, capture_size=len(data), blocks=list(blocks))
    for key in ("DVFS", "MINLOCK"):
        if key not in blocks:
            continue
        block = blocks[key]
        parser, tag = block.word(), block.tag()
        domains = block.directory()
        result[key] = dict(parser=parser, version=tag, domains={})
        for name, part in domains.items():
            if key == "DVFS":
                item = dvfs(part, parser)
            else:
                item = list(struct.iter_unpack("<II", part.take(8*part.word())))
            result[key]["domains"][name] = item
    return result


def report(info):
    print("ECT", repr(info["version"]), "declared bytes", info["declared_size"],
          "captured bytes", info["capture_size"])
    print("Blocks:", ", ".join(info["blocks"]))
    for key in ("DVFS", "MINLOCK"):
        if key not in info:
            print(key, "absent")
            continue
        b = info[key]
        print(key, "parser", b["parser"], "version", repr(b["version"]))
        for name, d in b["domains"].items():
            if key == "MINLOCK":
                print(name, "main/sub:", " ".join(f"{a}/{b}" for a,b in d))
            else:
                print(name, "min/max", d["min_raw"], d["max_raw"],
                      "boot/resume indices", d["boot_index"], d["resume_index"])
                print("  level/flag:", " ".join(f"{v}/{f}" for v,f in d["levels"]))
                for warning in d["warnings"]:
                    print("  WARNING:", warning)
    print("Raw table values only. Live frequencies and dependency targets remain unverified.")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("file", type=Path, nargs="?", default=Path("ect-full.bin"))
    p.add_argument("--sha256", help="expected tablet digest")
    p.add_argument("--json", type=Path, help="create a private local report, refusing overwrite")
    args = p.parse_args()
    data = args.file.read_bytes()
    if args.sha256 and hashlib.sha256(data).hexdigest() != args.sha256.lower():
        raise ValueError("SHA256 does not match the tablet")
    info = decode(data)
    report(info)
    if args.json:
        import os
        fd = os.open(args.json, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        with os.fdopen(fd, "w") as out:
            json.dump(info, out, indent=2)
            out.write("\n")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as exc:
        sys.exit(f"ECT decoder stopped: {exc}")
