#!/usr/bin/env bash
# Read-only hardware enablement audit helper for SM-T575 (Duranium NixOS).
# Safe to run on-device: performs NO writes, NO module loads, NO register pokes,
# NO GPIO changes, and NO partition access.
set -euo pipefail

section() {
  printf '\n=== %s ===\n' "$1"
}

section "System & Kernel"
uname -a || true
if [ -r /proc/device-tree/model ]; then
  printf 'dt_model: %s\n' "$(tr -d '\0' < /proc/device-tree/model)"
fi
if [ -r /proc/device-tree/compatible ]; then
  printf 'dt_compatible: %s\n' "$(tr '\0' ' ' < /proc/device-tree/compatible)"
fi
if [ -r /proc/cmdline ]; then
  printf 'cmdline: %s\n' "$(cat /proc/cmdline)"
fi

section "USB Controllers, Role Switch & Gadget"
ls -la /sys/class/udc/ /sys/class/usb_role/ /sys/class/typec/ /sys/class/extcon/ 2>/dev/null || true
for p in /sys/class/udc/*/state; do
  [ -r "$p" ] && printf '%s: %s\n' "$p" "$(cat "$p")"
done
for p in /sys/class/usb_role/*/role; do
  [ -r "$p" ] && printf '%s: %s\n' "$p" "$(cat "$p")"
done
if command -v lsusb >/dev/null 2>&1; then
  lsusb || true
else
  echo "(lsusb not installed)"
fi

section "Relevant Loaded Kernel Modules"
if [ -r /proc/modules ]; then
  grep -E '^(dwc3|xhci|phy_exynos|usb_storage|uas|sr_mod|sg|isofs|udf|snd_usb_audio|usbhid|hid_generic|joydev|cdc_acm|cdc_wdm|cdc_mbim|qmi_wwan|r8152|ax8817|smsc95xx|aqc111|ftdi_sio|ch341|cp210x|pl2303|option|udl|gm12u320|s2mps11|sec_acpm|acpm_protocol|exynos_mailbox|max77705|sm5504|snd_soc_exynos9810_abox|snd_soc_rt5665|snd_soc_gtactive3|t575_tas2562|panfrost|brcmfmac|btbcm|hci_uart)\b' /proc/modules | sort || echo "(none matching)"
fi

section "Available Kernel Modules Check (Selected Features)"
MODDIR="/lib/modules/$(uname -r)"
if [ ! -d "$MODDIR" ] && [ -d "/run/booted-system/kernel-modules/lib/modules/$(uname -r)" ]; then
  MODDIR="/run/booted-system/kernel-modules/lib/modules/$(uname -r)"
fi
echo "moddir: $MODDIR"
for m in xhci_hcd xhci_plat_hcd dwc3 dwc3_exynos phy_exynos5_usbdrd phy_exynos_ufs \
         usb_storage uas sr_mod sg isofs udf joydev snd_usb_audio \
         r8152 ax88179_178a aqc111 smsc95xx cdc_mbim qmi_wwan \
         cdc_acm cdc_wdm usbserial cp210x ftdi_sio ch341 pl2303 option \
         udl gm12u320 s2mps11 acpm_protocol sec_acpm exynos_mailbox \
         snd_soc_exynos9810_abox snd_soc_rt5665 t575_tas2562_safeactive; do
  if modinfo -b "${MODDIR%/lib/modules/*}" -k "$(uname -r)" "$m" >/dev/null 2>&1; then
    printf '  present: %s\n' "$m"
  else
    printf '  missing: %s\n' "$m"
  fi
done

section "Storage & Optical Devices"
lsblk -o NAME,SIZE,TYPE,TRAN,FSTYPE,LABEL,MOUNTPOINTS 2>/dev/null || true
ls -la /dev/sr* /dev/sg* /dev/mmcblk* /dev/sd* 2>/dev/null || echo "(no extra block/sg nodes)"

section "DRM Connectors & Display"
for c in /sys/class/drm/card*-*; do
  [ -d "$c" ] || continue
  status="$(cat "$c/status" 2>/dev/null || echo unknown)"
  enabled="$(cat "$c/enabled" 2>/dev/null || echo unknown)"
  printf '  %s: status=%s enabled=%s\n' "$(basename "$c")" "$status" "$enabled"
done

section "Audio Subsystem (Read-Only, TAS2562 Safety Preserved)"
if [ -r /proc/asound/cards ]; then
  cat /proc/asound/cards
else
  echo "(/proc/asound/cards not present)"
fi
if command -v aplay >/dev/null 2>&1; then
  aplay -l 2>&1 || true
fi
if [ -r /sys/module/t575_tas2562_safeactive/parameters/allow_activation ]; then
  printf 'tas2562 allow_activation: %s\n' "$(cat /sys/module/t575_tas2562_safeactive/parameters/allow_activation)"
fi
if [ -d /sys/bus/i2c/drivers/t575-tas2562-safeactive ]; then
  echo "tas2562 safeactive driver bound entries:"
  ls -la /sys/bus/i2c/drivers/t575-tas2562-safeactive/ || true
fi

section "USB Power/PM Control (Read-Only)"
for f in /sys/bus/platform/drivers/dwc3/*/power/control /sys/class/scsi_host/*/device/power/control; do
  [ -r "$f" ] && printf '  %s = %s\n' "$f" "$(cat "$f")"
done

section "Hardware Boot Verification Note"
echo "This script is read-only diagnostics only. Passing checks do not imply safety for unverified hardware transitions (e.g. TAS2562 unmuting or OTG role switching)."
