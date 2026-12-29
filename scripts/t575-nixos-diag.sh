#!/usr/bin/env bash
# Read-only SM-T575 Duranium NixOS physical diagnostic collector.
#
# SAFETY: Strictly passive and read-only. Never writes sysfs/procfs, never
# loads/unloads kernel modules, never alters audio mixers, and never touches
# partitions or hardware registers. Keep active hardware tests separate.
set -euo pipefail

OUT_DIR="${1:-.}"
STAMP="$(date -u +%Y%m%d-%H%M%SZ)"
OUT_FILE="${OUT_DIR}/t575-diag-${STAMP}.txt"

mkdir -p "$OUT_DIR"

section() {
  printf '\n==================== %s ====================\n' "$1"
}

run_ro() {
  local desc="$1"
  shift
  printf '\n--- %s ---\n' "$desc"
  if "$@" 2>&1; then
    :
  else
    printf '(command exited %s or unavailable)\n' "$?"
  fi
}

{
  printf 'SM-T575 Duranium NixOS Read-Only Diagnostic Report\n'
  printf 'Generated (UTC): %s\n' "$STAMP"
  printf 'Mode: PASSIVE / READ-ONLY (no hardware verification implied)\n'

  section "1. BOOT STATUS & KERNEL"
  run_ro "uname -a" uname -a
  run_ro "kernel cmdline" cat /proc/cmdline
  run_ro "duranium release marker" cat /etc/duranium-nixos-release
  run_ro "os-release" cat /etc/os-release
  run_ro "booted vs current system" ls -ld /run/booted-system /run/current-system /nix/var/nix/profiles/system
  run_ro "uptime" uptime
  run_ro "systemd running state" systemctl is-system-running

  section "2. CPU FREQUENCIES, GOVERNORS & IDLE"
  run_ro "nproc / online CPUs" sh -c 'nproc; cat /sys/devices/system/cpu/online'
  run_ro "cpufreq policies" sh -c '
    for p in /sys/devices/system/cpu/cpufreq/policy*; do
      [ -d "$p" ] || continue
      echo "[$p]"
      for f in related_cpus scaling_driver scaling_governor scaling_min_freq scaling_max_freq scaling_cur_freq cpuinfo_cur_freq; do
        [ -r "$p/$f" ] && printf "  %s=%s\n" "$f" "$(cat "$p/$f" 2>/dev/null || echo unreadable)"
      done
    done
  '
  run_ro "cpuidle states (cpu0)" sh -c '
    for s in /sys/devices/system/cpu/cpu0/cpuidle/state*; do
      [ -d "$s" ] || continue
      printf "%s: name=%s disable=%s usage=%s time=%s\n" \
        "$(basename "$s")" \
        "$(cat "$s/name" 2>/dev/null || echo ?)" \
        "$(cat "$s/disable" 2>/dev/null || echo ?)" \
        "$(cat "$s/usage" 2>/dev/null || echo ?)" \
        "$(cat "$s/time" 2>/dev/null || echo ?)"
    done
  '

  section "3. MEMORY, ZRAM & PRESSURE"
  run_ro "free -h" free -h
  run_ro "swapon --show" swapon --show
  run_ro "zramctl" zramctl
  run_ro "PSI memory" cat /proc/pressure/memory
  run_ro "meminfo summary" grep -E '^(MemTotal|MemFree|MemAvailable|Buffers|Cached|SwapTotal|SwapFree|Zswap|Zswapped):' /proc/meminfo

  section "4. BATTERY & CHARGING"
  run_ro "power_supply sysfs" sh -c '
    for ps in /sys/class/power_supply/*; do
      [ -d "$ps" ] || continue
      echo "[$ps]"
      for f in type status capacity voltage_now current_now temp charge_control_end_threshold health online; do
        [ -r "$ps/$f" ] && printf "  %s=%s\n" "$f" "$(cat "$ps/$f" 2>/dev/null || echo unreadable)"
      done
    done
  '

  section "5. THERMAL SENSORS"
  run_ro "thermal zones" sh -c '
    for z in /sys/class/thermal/thermal_zone*; do
      [ -d "$z" ] || continue
      printf "%s: type=%s temp=%s\n" \
        "$(basename "$z")" \
        "$(cat "$z/type" 2>/dev/null || echo ?)" \
        "$(cat "$z/temp" 2>/dev/null || echo ?)"
    done
  '

  section "6. STORAGE & FILESYSTEMS"
  run_ro "lsblk" lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,PARTLABEL,MOUNTPOINTS,MODEL
  run_ro "df -h" df -h
  run_ro "mount (ext4/vfat/tmpfs)" sh -c 'mount | grep -E " (ext4|vfat) " || true'
  run_ro "UFS / MMC runtime PM" sh -c '
    for p in /sys/bus/platform/devices/*ufs*/power/control /sys/bus/platform/devices/*mmc*/power/control; do
      [ -r "$p" ] && printf "%s=%s\n" "$p" "$(cat "$p" 2>/dev/null || echo unreadable)"
    done
  '

  section "7. FIRMWARE AVAILABILITY"
  run_ro "firmware_class.path" cat /sys/module/firmware_class/parameters/path
  run_ro "/var/lib/firmware listing" sh -c '
    if [ -d /var/lib/firmware ]; then
      find /var/lib/firmware -maxdepth 3 -ls 2>/dev/null | head -n 80
    else
      echo "/var/lib/firmware missing"
    fi
  '

  section "8. FAILED SYSTEMD SERVICES"
  run_ro "systemctl --failed" systemctl --failed --no-pager
  run_ro "gtactive3-usb-prep status" systemctl status gtactive3-usb-prep --no-pager
  run_ro "duranium-nix-register status" systemctl status duranium-nix-register --no-pager

  section "9. USB ROLE SWITCHING & ENUMERATION"
  run_ro "usb_role" sh -c '
    for r in /sys/class/usb_role/*; do
      [ -e "$r" ] || continue
      printf "%s: role=%s\n" "$(basename "$r")" "$(cat "$r/role" 2>/dev/null || echo unreadable)"
    done
  '
  run_ro "UDC state" sh -c '
    for u in /sys/class/udc/*; do
      [ -e "$u" ] || continue
      printf "%s: state=%s current_speed=%s maximum_speed=%s\n" \
        "$(basename "$u")" \
        "$(cat "$u/state" 2>/dev/null || echo ?)" \
        "$(cat "$u/current_speed" 2>/dev/null || echo ?)" \
        "$(cat "$u/maximum_speed" 2>/dev/null || echo ?)"
    done
  '
  run_ro "dwc3 power/control" sh -c '
    for d in /sys/bus/platform/devices/*dwc3*/power/control /sys/bus/platform/devices/*.usb/power/control; do
      [ -r "$d" ] && printf "%s=%s\n" "$d" "$(cat "$d" 2>/dev/null || echo unreadable)"
    done
  '
  run_ro "lsusb -t" lsusb -t
  run_ro "lsusb" lsusb
  run_ro "USB modules" sh -c 'grep -E "^(dwc3|dwc3_exynos|phy_exynos5_usbdrd|xhci_hcd|xhci_plat_hcd|usb_role_switch|max77705|uas|usb_storage|udl|gm12u320|joydev|sg|sr_mod|isofs|udf) " /proc/modules || true'

  section "10. ALSA CARDS & PCM DEVICES"
  run_ro "/proc/asound/cards" cat /proc/asound/cards
  run_ro "/proc/asound/pcm" cat /proc/asound/pcm
  run_ro "audio modules" sh -c 'grep -E "^(snd_soc_exynos9810_abox|snd_soc_rt5665|t575_tas2562_safeactive|snd_soc_gtactive3lte_transport64|snd_usb_audio) " /proc/modules || true'
  run_ro "ALSA UCM2 dir" ls -la /run/current-system/sw/share/alsa/ucm2/conf.d/Galaxy_Tab_Acti

  section "11. TAS2562 SAFETY STATE"
  run_ro "allow_activation param" cat /sys/module/t575_tas2562_safeactive/parameters/allow_activation
  run_ro "max_session_ms param" cat /sys/module/t575_tas2562_safeactive/parameters/max_session_ms
  run_ro "4-004c sysfs telemetry" sh -c '
    for f in state fault_latched stats; do
      p="/sys/bus/i2c/devices/4-004c/$f"
      [ -r "$p" ] && printf "%s=%s\n" "$f" "$(cat "$p" 2>/dev/null || echo unreadable)"
    done
  '

  section "12. DRM CONNECTORS & DISPLAY"
  run_ro "DRM connectors" sh -c '
    for c in /sys/class/drm/card*-*; do
      [ -d "$c" ] || continue
      printf "%s: status=%s enabled=%s dpms=%s\n" \
        "$(basename "$c")" \
        "$(cat "$c/status" 2>/dev/null || echo ?)" \
        "$(cat "$c/enabled" 2>/dev/null || echo ?)" \
        "$(cat "$c/dpms" 2>/dev/null || echo ?)"
      [ -r "$c/modes" ] && head -n 5 "$c/modes" | sed "s/^/  mode: /"
    done
  '

  section "13. RELEVANT KERNEL LOGS"
  run_ro "dmesg filtered (tail 200)" sh -c '
    dmesg | grep -Ei "exynos|usb|dwc3|xhci|max77705|abox|rt5665|tas2562|drm|displayport|mmc|ufs|s2mps|brcmfmac|firmware|error|fail|defer|panic|oops" | tail -n 200
  '
} > "$OUT_FILE"

printf 'PASS: wrote read-only diagnostic report to %s (%s bytes)\n' \
  "$OUT_FILE" "$(wc -c < "$OUT_FILE")"
