#!/usr/bin/env python3
"""Read-only Exynos9810 limit candidates. Run next to decode_ect.py.
Reference: LineageOS/android_kernel_samsung_exynos9810 lineage-20
drivers/soc/samsung/{ect_parser.c,cal-if/vclk.c}, include/soc/samsung/ect_parser.h
and drivers/devfreq/exynos/exynos9810_bus_{mif,int}.c.
"""
import argparse
import hashlib
import struct
import sys
from pathlib import Path
from decode_ect import Reader, decode

FOCUS = {"dvfs_mif", "dvfs_int", "dvfs_fsys0", "dvfs_disp", "dvfs_disp_evt1",
         "dvfs_cpucl1", "dvfs_g3d"}


def asv(r, version):
    groups, levels, count = r.word(), r.word(), r.word()
    rates = [x[0] for x in struct.iter_unpack("<I", r.take(4*levels))]
    voltage_bytes = groups*levels*(1 if version >= 3 else 4)
    stride = 4 + (8 + 4*levels if version >= 2 else 0) + voltage_bytes
    r.check(count*stride <= len(r.data)-r.pos, "invalid ASV dimensions")
    tables = []
    for _ in range(count):
        ident = r.word()
        boot, resume, flags = None, None, None
        if version >= 2:
            boot, resume = r.word(True), r.word(True)
            flags = [r.word(True) for _ in rates]
        r.take(voltage_bytes)  # skip voltage cells; no group selection
        tables.append((ident, boot, resume, flags))
    return rates, tables


def gen(r):
    cols, rows = r.word(), r.word()
    r.check(cols >= 6 and rows*cols*4 <= len(r.data)-r.pos, "invalid MINMAX dimensions")
    return [[r.word() for _ in range(cols)] for _ in range(rows)]


def inspect(data):
    info = decode(data)
    blocks = Reader(data[:info["declared_size"]], "ECT")
    blocks.take(12)
    parts = blocks.directory()
    dvfs = info.get("DVFS", {}).get("domains", {})
    locks = info.get("MINLOCK", {}).get("domains", {})
    print("Dependency coverage in raw DVFS units (reference driver targets)")
    for src, dst in [("dvfs_cpucl1","dvfs_mif"), ("dvfs_mif","dvfs_int"),
                     ("dvfs_int","dvfs_fsys0")]:
        if src not in locks or src not in dvfs or dst not in dvfs:
            print(src, "->", dst, "missing table")
            continue
        levels = {x for x,_ in dvfs[src]["levels"]}
        targets = {x for x,_ in dvfs[dst]["levels"]}
        pairs = locks[src]
        keys = {x for x,_ in pairs}
        print(src, "->", dst, "missing keys", sorted(levels-keys),
              "extra keys", sorted(keys-levels), "unknown targets",
              sorted({y for _,y in pairs}-targets), "duplicate keys", len(pairs)-len(keys))
    for key in ("GEN","ASV"):
        if key not in parts:
            print(key, "absent")
            continue
        b = parts[key]
        version, tag = b.word(), b.tag()
        print(key, "parser", version, "version", repr(tag))
        try:
            entries = b.directory()
        except ValueError as exc:
            print("WARNING", exc)
            continue
        print("Tables:", ", ".join(entries))
        for name,r in entries.items():
            try:
                if key == "GEN" and name.upper().startswith("MINMAX_"):
                    domain = name[7:].lower()
                    if domain not in FOCUS:
                        continue
                    rows = gen(r)
                    print(name, "fusing/table/min/max/boot/resume (raw first six columns)")
                    for row in rows:
                        print(" ", *row[:6])
                elif key == "ASV" and name.lower() in FOCUS:
                    rates, tables = asv(r, version)
                    print(name, "ASV levels (raw)", *rates)
                    for ident, boot, resume, flags in tables:
                        print("  table", ident, "boot/resume indices", boot, resume,
                              "enable flags", flags)
            except ValueError as exc:
                print("WARNING", exc)
    print("No active ASV version selected. No live rates measured.")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("file", type=Path)
    p.add_argument("--sha256")
    args = p.parse_args()
    try:
        data = args.file.read_bytes()
        if args.sha256 and hashlib.sha256(data).hexdigest() != args.sha256.lower():
            raise ValueError("capture digest mismatch")
        inspect(data)
    except (ValueError, OSError) as exc:
        sys.exit(f"Stopped: {exc}")
