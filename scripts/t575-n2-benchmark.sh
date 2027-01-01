#!/usr/bin/env bash
# Reproducible Duranium N2 benchmark & baseline collector (SM-T575).
# Records raw measurements into a timestamped report for Alpine/r39 vs NixOS N2
# comparisons. Does not modify system configuration or claim improvements.
set -euo pipefail

OUT_DIR="${1:-.}"
STAMP="$(date -u +%Y%m%d-%H%M%SZ)"
OUT_FILE="${OUT_DIR}/t575-n2-bench-${STAMP}.txt"
mkdir -p "$OUT_DIR"

{
  echo "SM-T575 Duranium N2 Benchmark Report (raw measurements)"
  echo "Timestamp (UTC): ${STAMP}"
  echo "Kernel: $(uname -a)"

  echo ""
  echo "=== 1. BOOT & GRAPHICAL SESSION TIMING ==="
  systemd-analyze 2>&1 || true
  systemd-analyze blame 2>&1 | head -n 20 || true
  systemd-analyze critical-chain phosh.service 2>&1 || true

  echo ""
  echo "=== 2. IDLE MEMORY, PSS & ZRAM ==="
  if command -v duranium-mem-status >/dev/null 2>&1; then
    duranium-mem-status
  else
    free -h
    cat /proc/pressure/memory 2>/dev/null || true
    zramctl 2>/dev/null || true
  fi

  echo ""
  echo "=== 3. GRAPHICS / PANFROST ==="
  echo "PAN_MESA_DEBUG=${PAN_MESA_DEBUG:-unset}"
  if command -v eglinfo >/dev/null 2>&1; then
    eglinfo -B 2>&1 | head -n 40 || true
  fi

  echo ""
  echo "=== 4. STORAGE READ/WRITE MICROBENCH (64 MiB temporary file in /tmp) ==="
  TMPF="/tmp/duranium-bench-${STAMP}.bin"
  dd if=/dev/zero of="$TMPF" bs=1M count=64 conv=fdatasync 2>&1 || true
  dd if="$TMPF" of=/dev/null bs=1M 2>&1 || true
  rm -f "$TMPF"

  echo ""
  echo "=== 5. POWER & THERMAL SNAPSHOT ==="
  if command -v duranium-power-status >/dev/null 2>&1; then
    duranium-power-status
  fi

  echo ""
  echo "=== 6. INTERACTIVE CHECKLIST (RECORD MANUALLY ON TABLET) ==="
  echo "- OSK warm popup latency (target ~150 ms): ___ ms"
  echo "- OSK keypress-to-char feedback (target ~50 ms): ___ ms"
  echo "- Rapid typing dropped/reordered chars: ___"
  echo "- Clipboard multiline script copy/paste (browser <-> GNOME Console): PASS/FAIL"
  echo "- Ladybird / Firefox cold launch & idle PSS: ___ s / ___ MiB"
  echo "- LibreOffice (duranium-libreoffice-tablet) launch & touch usability: ___ s / notes"
} > "$OUT_FILE"

echo "PASS: wrote benchmark report to ${OUT_FILE} ($(wc -c < "$OUT_FILE") bytes)"
