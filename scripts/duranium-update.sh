#!/usr/bin/env bash
# Duranium NixOS CLI Update Prototype (native NixOS generations).
#
# Safety invariants:
#   - Never reboots automatically.
#   - Never switches channels or activates without explicit user approval.
#   - Checks battery level, free disk space, and kernel-change reboot requirement.
#   - Preserves previous NixOS generations and Android/r39/r35 recovery entries.
set -euo pipefail

CHANNEL_FILE="/etc/duranium/update-channel"
FLAKE_REF_FILE="/etc/duranium/update-flake-ref"
MIN_FREE_MIB=2048
MIN_BATTERY_PCT=25

channel() {
  if [ -r "$CHANNEL_FILE" ]; then cat "$CHANNEL_FILE"; else echo "development"; fi
}

flake_ref() {
  if [ -r "$FLAKE_REF_FILE" ]; then
    cat "$FLAKE_REF_FILE"
  else
    echo "github:Forenzo/samsung-gtactive3LTE/work/duranium-nixos-n2#sm-t575-n2"
  fi
}

check_battery() {
  local cap="/sys/class/power_supply/max170xx_battery/capacity"
  local st="/sys/class/power_supply/max170xx_battery/status"
  if [ -r "$cap" ]; then
    local pct status
    pct="$(cat "$cap")"
    status="$(cat "$st" 2>/dev/null || echo Unknown)"
    echo "Battery: ${pct}% (${status})"
    if [ "$status" != "Charging" ] && [ "$status" != "Full" ] && [ "$pct" -lt "$MIN_BATTERY_PCT" ]; then
      echo "ERROR: Battery below ${MIN_BATTERY_PCT}% and not charging. Connect charger before updating." >&2
      return 1
    fi
  fi
}

check_storage() {
  local avail_mib
  avail_mib="$(df -Pm /nix/store | awk 'NR==2 {print $4}')"
  echo "Available space on /nix/store: ${avail_mib} MiB (minimum ${MIN_FREE_MIB} MiB)"
  if [ "$avail_mib" -lt "$MIN_FREE_MIB" ]; then
    echo "ERROR: Insufficient free space on /nix/store. Run nix-collect-garbage first." >&2
    return 1
  fi
}

cmd="${1:-status}"
case "$cmd" in
  status)
    echo "=== DURANIUM UPDATE STATUS ==="
    echo "Channel:        $(channel)"
    echo "Flake target:   $(flake_ref)"
    echo "Booted system:  $(readlink -f /run/booted-system 2>/dev/null || echo unknown)"
    echo "Current system: $(readlink -f /run/current-system 2>/dev/null || echo unknown)"
    echo "Booted kernel:  $(readlink -f /run/booted-system/kernel 2>/dev/null || echo unknown)"
    echo "Current kernel: $(readlink -f /run/current-system/kernel 2>/dev/null || echo unknown)"
    if [ "$(readlink -f /run/booted-system/kernel 2>/dev/null || true)" != "$(readlink -f /run/current-system/kernel 2>/dev/null || true)" ]; then
      echo "Reboot status:  REBOOT REQUIRED (staged kernel differs from booted kernel)"
    else
      echo "Reboot status:  Up to date (no kernel reboot pending)"
    fi
    ;;

  generations)
    nixos-rebuild list-generations
    ;;

  check)
    target="$(flake_ref)"
    echo "Checking ${target} (no activation)..."
    cur_sys="$(readlink -f /run/current-system 2>/dev/null || echo none)"
    cur_kern="$(readlink -f /run/booted-system/kernel 2>/dev/null || echo none)"
    new_drv="$(nix eval --raw "${target%#*}#nixosConfigurations.${target#*#}.config.system.build.toplevel.drvPath")"
    new_kdrv="$(nix eval --raw "${target%#*}#nixosConfigurations.${target#*#}.config.boot.kernelPackages.kernel.drvPath")"
    echo "Current system:   ${cur_sys}"
    echo "Current kernel:   ${cur_kern}"
    echo "Candidate drv:    ${new_drv}"
    echo "Candidate kernel: ${new_kdrv}"
    echo "Run 'sudo duranium-update apply' after reviewing to stage/activate."
    ;;

  apply)
    if [ "$(id -u)" -ne 0 ]; then
      echo "ERROR: apply requires root (sudo duranium-update apply)." >&2
      exit 1
    fi
    check_battery
    check_storage
    target="$(flake_ref)"
    echo "Building candidate closure for ${target} (no activation yet)..."
    nixos-rebuild build --flake "$target"
    new_kernel="$(readlink -f ./result/kernel 2>/dev/null || echo unknown)"
    booted_kernel="$(readlink -f /run/booted-system/kernel 2>/dev/null || echo unknown)"
    if [ "$new_kernel" != "$booted_kernel" ]; then
      echo "Kernel changed: staging for next boot only (nixos-rebuild boot). Will NOT reboot automatically."
      mountpoint -q /boot || mount /boot
      nixos-rebuild boot --flake "$target"
      echo "PASS: Update staged. Reboot manually when ready."
    else
      echo "Kernel unchanged (userspace-only update): activating live (nixos-rebuild switch)."
      mountpoint -q /boot || mount /boot || true
      nixos-rebuild switch --flake "$target"
      echo "PASS: Userspace update activated live without reboot."
    fi
    ;;

  rollback)
    if [ "$(id -u)" -ne 0 ]; then
      echo "ERROR: rollback requires root (sudo duranium-update rollback)." >&2
      exit 1
    fi
    nixos-rebuild switch --rollback
    echo "PASS: Rolled back to previous NixOS generation."
    ;;

  *)
    echo "Usage: duranium-update [status|check|generations|apply|rollback]" >&2
    exit 2
    ;;
esac
