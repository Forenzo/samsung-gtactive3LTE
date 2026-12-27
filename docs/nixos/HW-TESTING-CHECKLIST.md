# SM-T575 Hardware Enablement — Physical Testing Checklist

> **Status:** Checklist only. **None of the items below have been verified on physical SM-T575 hardware under NixOS.**
> Always preserve Android partitions, the verified r39 baseline, and r35 recovery before testing any experimental kernel or DT overlay.

## Pre-Test Safety Gate

- [ ] Confirm `work/duranium-nixos` baseline N1 (`3aaab36c` or newer) boots cleanly and SSH key-only login works.
- [ ] Keep r39 and r35 `systemd-boot` entries untouched and verify rollback via `docs/nixos/HARDWARE-TEST-AND-ROLLBACK.md`.
- [ ] Run `bash scripts/nixos-hw-audit.sh` (read-only) and save output as the baseline snapshot.
- [ ] Confirm `/sys/module/t575_tas2562_safeactive/parameters/allow_activation` reads `N` and `dwc3`/`scsi` `power/control` read `on`.

## Build Targets (GitHub Actions `t575-nixos-build` or native ARM64 Nix)

- **Clean N1 baseline:** `workflow_dispatch` with `target=sm-t575` (EFI entry `duranium-nixos-n1`, `exynos9810-gtactive3.dtb`, `kernel-exynos9810`).
- **Experimental USB host/OTG + deterministic headphone audio:** `workflow_dispatch` with `target=sm-t575-hw-exp` (EFI entry `duranium-nixos-hw-exp`, `exynos9810-gtactive3-otg.dtb`, `kernel-exynos9810-hw-exp`; DP scaffold OFF, speaker locked).
- **Independent compile-test targets (not enabled in `sm-t575-hw-exp`):**
  - `.#packages.aarch64-linux.kernel-exynos9810-hw-exp-dp` (DisplayPort AUX/bridge scaffold, `enable_hw_access=0`).
  - `.#packages.aarch64-linux.kernel-exynos9810-hw-exp-spk` (hardened E10+ TAS2562 speaker driver, `allow_activation=0`).

## 1. USB Peripheral Baseline & Gadget Preservation

- [ ] Base DTB (`exynos9810-gtactive3.dtb`, `dr_mode="peripheral"`): confirm `gtactive3-usb-prep.service` succeeded and USB NCM gadget still enumerates on host PC.
- [ ] Only on the separate **`duranium-nixos-hw-exp`** boot entry (`kernel-exynos9810-hw-exp` + `exynos9810-gtactive3-otg.dtb`):
  - [ ] Without OTG adapter attached, confirm default role stays `peripheral` and gadget debug link enumerates.
  - [ ] Attach known-safe passive USB-C OTG adapter + **externally powered** USB hub: confirm `/sys/class/usb_role/*/role` switches to `host` and `xhci_hcd` / `xhci_plat_hcd` load cleanly.
  - [ ] Detach adapter: confirm VBUS 5 V boost turns off and role switches back to `peripheral`. If gadget fails to re-enumerate, run `sudo gtactive3-usb-recovery` and record output.
  - [ ] Note: USB operates at **USB 2.0 High-Speed** (`maximum-speed = "high-speed"`) until Exynos 9810 PIPE3 SuperSpeed PHY support is added.

## 2. USB Peripherals (via Powered Hub in Host Mode)

- [ ] **Keyboard / mouse / controller:** verify enumeration in `lsusb`, input events via `evtest`, and legacy `/dev/input/js*` if `joydev` loaded.
- [ ] **USB mass storage / UAS:** connect spare FAT32/ext4 USB stick; confirm `lsblk`, read/write checksum test, clean `umount`. Note whether `uas` or `usb-storage` bound.
- [ ] **USB Ethernet:** connect adapter (`r8152`, `ax88179_178a`, `aqc111`, `smsc95xx`); confirm interface appears, DHCP/ping works, clean unplug.
- [ ] **USB audio:** connect class-compliant USB DAC/headset; confirm `aplay -l` lists it and short low-volume 48 kHz tone plays cleanly.
- [ ] **Optical drive / SCSI generic:** connect **externally powered** USB DVD/BD drive; confirm `/dev/sr0` and `/dev/sg*` appear, test read-only ISO9660 and UDF disc mounts.
- [ ] **USB serial:** connect CP210x / FTDI / CH341 / PL2303 / CDC-ACM adapter; confirm `/dev/ttyUSB*` or `/dev/ttyACM*` appears and loopback test passes at 115200 8N1.

## 3. External Display Investigation & USB Graphics

- [ ] **Stock SM-T575 DP wiring verification (no driver writes):** follow checklist in [`docs/nixos/DISPLAYPORT-RESEARCH.md`](./DISPLAYPORT-RESEARCH.md) §6 before enabling `enable_hw_access=1`.
- [ ] **USB graphics fallback (`udl`):** if testing a DisplayLink DL-1x5 USB 2.0 adapter in host mode, confirm `udl` loads, new `/sys/class/drm/card*-*` connector appears, and `edid-decode` parses monitor EDID.
- [ ] Leave native DP Alt Mode (`CONFIG_TYPEC` / `CONFIG_TYPEC_DP_ALTMODE`) disabled in `sm-t575-hw-exp` until dedicated Exynos 9810 PHY/mux/PD drivers exist.

## 4. Audio Subsystem (Headphones & Opt-In E10+ TAS2562)

- [ ] Run `t575-audio-status` and confirm card 0 (`Active3` / `snd_soc_gtactive3lte_transport64`) registers automatically **across reboot** with distinct PCM0 (RT5665 headset) and PCM1 (TAS2562).
- [ ] Verify `Galaxy_Tab_Acti.conf` / `HiFi.conf` appear under `/run/current-system/sw/share/alsa/ucm2/conf.d/Galaxy_Tab_Acti/`.
- [ ] **3.5 mm Headphones (`hw:0,0`):** test sustained low-volume audio playback with the validated RT5665 mixer route and verify plug/unplug detection.
- [ ] **Default locked TAS2562 (`hw:0,1` on `sm-t575-hw-exp`):** confirm `allow_activation` reads `N`, opening PCM1 fails safely with `-EPERM`, and `GPM40-0` remains LOW.
- [ ] **Opt-in E10+ speaker validation (ONLY on `kernel-exynos9810-hw-exp-spk`, supervised):**
  - [ ] Prior Nov 23 baseline: E9 (`501.4 ms` 440 Hz tone) and E10 (`2.005 s` sustained preview) both passed audibly with `GPM40-0` LOW and exit 0.
  - [ ] Boot with `t575_tas2562_safeactive.allow_activation=1 t575_tas2562_safeactive.max_session_ms=2000` only during supervised testing.
  - [ ] Trigger a 4 s quiet 48 kHz `S32_LE` stereo PCM on `hw:0,1`; check `/sys/bus/i2c/devices/4-004c/{state,fault_latched,stats}` shows `state=off`, `fault_latched=0`, `completed=1`, `last_active_ms` ~2000.
  - [ ] Test early abort (Ctrl-C at ~500 ms), verify immediate silence and `state=off`, then test sequential second open after clean completion.
  - [ ] Do **not** increase `max_session_ms` above 5000 ms or raise gain above `AMP_LEVEL=0x00` / `-45 dB` DVC until separately reviewed and approved.
