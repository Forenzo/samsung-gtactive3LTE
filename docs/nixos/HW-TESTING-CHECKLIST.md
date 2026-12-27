# SM-T575 Hardware Enablement — Physical Testing Checklist

> **Status:** Checklist only. **None of the items below have been verified on physical SM-T575 hardware under NixOS.**
> Always preserve Android partitions, the verified r39 baseline, and r35 recovery before testing any experimental kernel or DT overlay.

## Pre-Test Safety Gate

- [ ] Confirm `work/duranium-nixos` baseline N1 (`3aaab36c` or newer) boots cleanly and SSH key-only login works.
- [ ] Keep r39 and r35 `systemd-boot` entries untouched and verify rollback via `docs/nixos/HARDWARE-TEST-AND-ROLLBACK.md`.
- [ ] Run `bash scripts/nixos-hw-audit.sh` (read-only) and save output as the baseline snapshot.
- [ ] Confirm `/sys/module/t575_tas2562_safeactive/parameters/allow_activation` reads `N` and `dwc3`/`scsi` `power/control` read `on`.

## 1. USB Peripheral Baseline & Gadget Preservation

- [ ] Base DTB (`exynos9810-gtactive3.dtb`, `dr_mode="peripheral"`): confirm `gtactive3-usb-prep.service` succeeded and USB NCM gadget still enumerates on host PC.
- [ ] Only on a **separate experimental boot entry** carrying the single grouped experimental kernel (`configs/t575-nixos-hw-audit.config`) + opt-in `exynos9810-gtactive3-otg.dtso`:
  - [ ] Without OTG adapter attached, confirm default role stays `peripheral` and gadget debug link enumerates.
  - [ ] Attach known-safe passive USB-C OTG adapter + **externally powered** USB hub: confirm `/sys/class/usb_role/*/role` switches to `host` and `xhci_hcd` / `xhci_plat_hcd` load cleanly.
  - [ ] Detach adapter: confirm VBUS 5 V boost turns off and role switches back to `peripheral` (gadget re-enumerates without reboot).

## 2. USB Peripherals (via Powered Hub in Host Mode)

- [ ] **Keyboard / mouse / controller:** verify enumeration in `lsusb`, input events via `evtest`, and legacy `/dev/input/js*` if `joydev` loaded.
- [ ] **USB mass storage / UAS:** connect spare FAT32/ext4 USB stick; confirm `lsblk`, read/write checksum test, clean `umount`. Note whether `uas` or `usb-storage` bound.
- [ ] **USB Ethernet:** connect adapter (`r8152`, `ax88179_178a`, `aqc111`, `smsc95xx`); confirm interface appears, DHCP/ping works, clean unplug.
- [ ] **USB audio:** connect class-compliant USB DAC/headset; confirm `aplay -l` lists it and short low-volume 48 kHz tone plays cleanly.
- [ ] **Optical drive / SCSI generic:** connect **externally powered** USB DVD/BD drive; confirm `/dev/sr0` and `/dev/sg*` appear, test read-only ISO9660 and UDF disc mounts.
- [ ] **USB serial:** connect CP210x / FTDI / CH341 / PL2303 / CDC-ACM adapter; confirm `/dev/ttyUSB*` or `/dev/ttyACM*` appears and loopback test passes at 115200 8N1.

## 3. External Display Investigation & USB Graphics

- [ ] **Stock SM-T575 DP wiring verification (no driver writes):** inspect stock T575 DTBO for `displayport@11090000`, `displayport_phy@110a0000`, and any USB-C SuperSpeed/SBU mux or redriver IC before planning native DP driver work.
- [ ] **USB graphics fallback (`udl`):** if testing a DisplayLink DL-1x5 USB 2.0 adapter in host mode, confirm `udl` loads, new `/sys/class/drm/card*-*` connector appears, and `edid-decode` parses monitor EDID.
- [ ] Leave native DP Alt Mode (`CONFIG_TYPEC` / `CONFIG_TYPEC_DP_ALTMODE`) disabled until dedicated Exynos 9810 DP/PHY/mux/PD drivers exist.

## 4. Audio Subsystem (Headphones & TAS2562 Safety)

- [ ] Confirm `/proc/asound/cards` and `aplay -l` register the Exynos 9810 card with distinct PCM0 (RT5665 headset) and PCM1 (TAS2562 locked speaker).
- [ ] Verify `gtactive3lte_transport64` binds and RT5665 PLL1 configures cleanly (`sysclk = rate * 512`); note expected `-EINVAL` warning on `ABOX UAIF0` `set_tristate()`.
- [ ] **3.5 mm Headphones (`hw:0,0`):** test sustained low-volume audio playback with the validated RT5665 mixer route and verify plug/unplug detection.
- [ ] **TAS2562 speaker (`hw:0,1`):** confirm driver stays `t575-tas2562-safeactive`, `allow_activation` reads `N`, opening PCM1 fails safely with `-EPERM`, and `GPM40-0` remains LOW (silent, zero unverified I2C writes).
- [ ] Do **not** deploy `HiFi-t575-e10-candidate.conf` or enable unrestricted speaker output until a bounded safe-active state machine is separately reviewed and hardware-tested.
