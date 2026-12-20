#!/bin/bash
# Offline host-side unit tests for SM-T575 r40 memory bandwidth & PM patches.
# Extracts the exact headers directly from the tracked kernel patches and
# compiles + runs test_r40_memory_pm.c (with ASan/UBSan when available).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
PDIR=$REPO/pmos/aports/device/testing/linux-postmarketos-exynos9810
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

python3 - "$PDIR" "$WORK" <<'PY'
from pathlib import Path
import sys

pdir = Path(sys.argv[1])
work = Path(sys.argv[2])
targets = [
    ("t575-r40-ppmu.patch", "include/soc/samsung/exynos9810-ppmu-calc.h"),
    ("t575-r40-bts-bw.patch", "include/soc/samsung/exynos9810-bw.h"),
    ("t575-r40-mem-devfreq.patch", "include/soc/samsung/exynos9810-mem-devfreq.h"),
]
for patch_name, header_path in targets:
    text = (pdir / patch_name).read_text()
    marker = f"diff --git a/{header_path} b/{header_path}\n"
    assert marker in text, f"{patch_name} missing {header_path}"
    section = text.split(marker, 1)[1]
    lines = []
    in_hunk = False
    for line in section.splitlines():
        if line.startswith("diff --git "):
            break
        if line.startswith("@@ "):
            in_hunk = True
            continue
        if in_hunk and line.startswith("+"):
            lines.append(line[1:])
    assert lines, f"no lines extracted for {header_path}"
    out = work / Path(header_path).name
    out.write_text("\n".join(lines) + "\n")
    print(f"Extracted {out.name} ({len(lines)} lines) from {patch_name}")
PY

SAN_FLAGS=""
if ${CC:-cc} -fsanitize=address,undefined -x c - -o "$WORK/san_probe" <<<'int main(void){return 0;}' 2>/dev/null; then
    SAN_FLAGS="-fsanitize=address,undefined"
fi

${CC:-cc} -O2 -Wall -Wextra -Werror $SAN_FLAGS -I"$WORK" "$HERE/test_r40_memory_pm.c" -o "$WORK/test_r40_memory_pm"
"$WORK/test_r40_memory_pm"

# Verify all experimental kernel options default to disabled in the patches.
python3 - "$PDIR" <<'PY'
from pathlib import Path
import sys

pdir = Path(sys.argv[1])
checks = [
    ("t575-r40-bts-bw.patch", "static bool enable_trex_qos;"),
    ("t575-r40-mem-devfreq.patch", "static bool enable_scaling;"),
    ("t575-r40-runtime-pm.patch", "static bool csis_pm_autosuspend;"),
    ("t575-r40-runtime-pm.patch", "static bool abox_runtime_pm;"),
    ("t575-r40-runtime-pm.patch", "static bool e9810_rpm_hibern8;"),
]
for name, needle in checks:
    s = (pdir / name).read_text()
    assert f"+{needle}" in s, f"{name}: missing default-off gate {needle}"
print("ok 8 - all experimental kernel module parameters default to disabled")
PY
