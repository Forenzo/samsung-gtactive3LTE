# Duranium N2 — Tablet Environment, Performance & Update Infrastructure

> **Branch:** `work/duranium-nixos-n2` (built atop `work/duranium-nixos-hw-audit` @ `e42ff2dc`; preserves `work/duranium-nixos` @ `3aaab36c`, Android, r39, and r35).
> **Hardware target:** SM-T575 (Exynos 9810, Mali-G72 r0p1, 4 GB RAM, **256 GB development microSD**; internal UFS untouched).
> **Verification boundary:** Features below are clearly tagged **Implemented**, **Compile/CI-Tested**, or **Pending Physical Verification**. No hardware or performance improvement is claimed until measured on the actual tablet.

## 1. Graphical Stack & Mali-G72 Acceleration (`nix/modules/desktop/phosh.nix`)

- **Native NixOS Phosh:** Uses `services.desktopManager.phosh` (`phosh 0.59.0`, `phoc 0.59.0`, `stevia 0.59.0`, `phosh-mobile-settings 0.59.0`, `ibus` Wayland frontend).
- **Critical Mali-G72 r0p1 (Panfrost Bifrost v6) fix:** Recovered from Alpine (`panfrost-environment.conf` / `panfrost-profile.sh`): `PAN_MESA_DEBUG=noafbc` is injected in `systemd.services.phosh.environment`, `environment.sessionVariables`, and `/etc/profile` (`environment.extraInit`) so `phoc` never advertises AFBC 32x8 modifiers (which split Bifrost v6 16x16 tiles and cause `DATA_INVALID_FAULT` and corrupted glyphs).
- **Display scaling & ergonomics:** `DSI-1` defaults to `scale = 1.5` (`800×1280` logical workspace on `1200×1920`), `iio-sensor-proxy` for auto-rotation/ALS, BlueZ (off at boot), UDisks2/GVfs removable storage, and Active3 hardware keys (`XF86HomePage`, `XF86LaunchA`, `XF86Launch1` screenshot) recovered from `90_gtactive3wifi.gschema.override`.
- **Headless recovery safety:** `sshd.service` starts in `multi-user.target`, `getty@tty2` stays enabled, `phosh.service` caps crash loops (`StartLimitBurst=5`/`60s`), and both `phosh` and `sshd` set `ManagedOOMPreference=avoid`.

## 2. On-Screen Keyboard, Terminal & Clipboard

- **Why Alpine's OSK felt sluggish:** Legacy `squeekboard` (Rust/GTK3) combined cold startup, heavy layout redraws, and animated slide transitions on Mali-G72.
- **N2 default:** `stevia 0.59.0` (Phosh's persistent native C/GTK OSK wired through `ibus` Wayland) with `duranium.phosh.reducedMotion = true` (`enable-animations = false`) to target `<150 ms` warm popup and `<50 ms` keypress feedback (physical benchmark pending via `duranium-osk-info` and `t575-n2-benchmark`). `squeekboard 1.43.1` and `maliit-keyboard` remain optionally installable (`duranium.phosh.osk.installBenchmarkCandidates = true`) for side-by-side tablet benchmarking.
- **Terminal & Clipboard:** `gnome-console 51.0` (touch selection, long-press Copy/Paste/Select All, bracketed paste, `Ctrl+Shift+C/V`, Phosh terminal OSK layout) + `wl-clipboard 2.3.0` (`wl-copy`/`wl-paste`). Optional `foot 1.28.0` and bounded text-only `cliphist 0.7.0` (`duranium.phosh.clipboardHistory.enable = false` default for privacy; `duranium-clip-clear` wipes history).

## 3. Browsers (Ladybird & Firefox) and Office (LibreOffice)

- **Ladybird (`packages.aarch64-linux.ladybird`, `0-unstable-2026-11-01`):** Available directly in our pinned `nixpkgs` for `aarch64-linux`! Exposed as an independent flake package and opt-in module (`duranium.apps.ladybird.enable = false` default) so it **never** triggers a kernel rebuild. **Maturity note:** Ladybird is pre-alpha/experimental and **not** security-hardened for sensitive banking/auth workflows; `firefox 162.0.1` stays installed in `everyday` as the compatibility fallback.
- **LibreOffice (`26.8` series):** Included in `duranium.apps.bundle = "office"` (or `"workstation"`) with a Duranium tablet launcher (`duranium-libreoffice-tablet` + `.desktop` entry) that applies **per-app** GTK3 Wayland scaling (`SAL_USE_VCLPLUGIN=gtk3`, `GDK_SCALE=1`, `GDK_DPI_SCALE=1.25` overrideable via `DURANIUM_LO_DPI_SCALE`) without changing global Phosh scale. Full desktop LibreOffice remains available when docked; `abiword` + `gnumeric` are selectable via `duranium.apps.offlineOfficeAlternatives = true`.
- **Flatpak:** Enabled by default with `xdg-desktop-portal-phosh`/`gtk` and `duranium-flathub-setup`; `gnome-software` stays opt-in (`enableSoftwareCenter = false`) to save RAM on 4 GB.

## 4. Duranium Memory Care (`nix/modules/profiles/memory-care.nix`)

| Profile | ZRAM Algo | ZRAM % | `swappiness` | `vfs_cache_pressure` | `earlyoom` min mem / swap |
|---|---|---|---|---|---|
| `performance` | `lz4` | 25% | 40 | 75 | 5% / 10% |
| `balanced` *(default)* | `lzo-rle` | 50% | 90 | 100 | 7% / 15% |
| `memory-saver` | `zstd` | 75% | 120 | 125 | 10% / 20% |
| `extreme-memory-saver` | `zstd` | 100% | 150 | 150 | 12% / 25% |

- Single OOM daemon: `systemd.oomd.enable = false` while `earlyoom` protects `systemd|sshd|phosh|phoc|stevia|squeekboard|pipewire|wireplumber|gnome-console|nix-daemon` and prefers background web/compiler workers.
- Enables MGLRU if supported by the kernel; includes `duranium-mem-status` for RAM, ZRAM ratio, PSI, and top PSS reporting.

## 5. Power, 256 GB microSD Storage, Desktop Mode & Updates

- **Power (`power.nix`):** Single daemon (`tuned` with `ppdSupport = true` for Phosh quick settings + `upower`; `tlp` and standalone `power-profiles-daemon` forced off), systemd timer coalescing (`1m`), `duranium-battery-care`, and `duranium-power-status`.
- **Storage (`storage.nix`):** Tuned for the **256 GB development microSD** — keeps ext4 journaling & write barriers intact, bounds persistent journal to `128M` (`32M` runtime), keeps `/tmp` off tmpfs (4 GB RAM safety), and runs weekly Nix GC (`--delete-older-than 14d`) preserving recovery generations.
- **Desktop mode (`desktop-mode.nix`):** Optional `labwc 0.20.2` (`duranium.desktopMode.enable = false` default) with manual switching (`duranium-desktop-mode`) so two compositors never run simultaneously.
- **Update infrastructure (`updater.nix` + `scripts/duranium-update.sh`):** Native NixOS generation CLI prototype (`duranium-update status|check|generations|apply|rollback`) with `stable`/`testing`/`development` channel policy, battery (`>=25%`) & storage (`>=2 GiB`) gates, automatic live `switch` for userspace-only updates vs `boot`-only staging for kernel updates (never auto-reboots).
- **Binary distribution strategy:** GitHub Actions caches are ephemeral CI caches, not public update distribution. Standard packages come from `cache.nixos.org`; Duranium-specific outputs (kernel, `gtactive3-usb-prep`, optional Ladybird) should be published to a signed Cachix (free tier for open source) or self-hosted `nix-serve`/S3 binary cache once N2 is physically validated.

## 6. Hardware Support Investigation Classification (SM-T575)

| Feature | Classification | Notes |
|---|---|---|
| Internal DSI display & Panfrost Mali-G72 | **Userspace integration (`PAN_MESA_DEBUG=noafbc`)** | Working on r39 Alpine; wired in N2 `phosh.nix` (physical NixOS test pending) |
| Touchscreen (HX83102E) & Wacom stylus | **Already working (r39 kernel)** | Enabled in r39 kernel/DT; palm rejection & stylus gestures to test in N2 |
| Wi-Fi (BCM4375) & Bluetooth | **Userspace + external `/var/lib/firmware`** | `brcmfmac` + BlueZ; proprietary blobs stay outside Git |
| RT5665 headphones (`hw:0,0`) | **Userspace integration** | Deterministic `softdep` + UCM2 + PipeWire in `t575-audio.nix` |
| TAS2562 speaker (`hw:0,1`) | **Driver development (opt-in E10+)** | Prior Nov 23 E9/E10 audible; hardened `t575_tas2562_e10_optin.c` compile-tested, locked by default |
| USB host/OTG (USB 2.0 HS) & peripherals | **Kernel config + DT overlay (compiled)** | Built in `kernel-exynos9810-hw-exp` + `exynos9810-gtactive3-otg.dtb` |
| USB SuperSpeed (5 Gbps) | **Driver development required** | `phy-exynos5-usbdrd.c` lacks Exynos 9810 PIPE3 SS PHY init |
| Native DisplayPort Alt Mode | **Driver development + DTBO confirmation** | Compile-tested AUX/bridge scaffold in `0002-drm-exynos9810-dp-scaffold.patch`; needs SM-T575 DTBO |
| IIO sensors (accel/gyro/ALS) | **Userspace integration (`iio-sensor-proxy`)** | Enabled in N2; verify sensor hub (`bcm4775`) channels on tablet |
| Camera sensors & Exynos ISP | **Userspace (`libcamera` SoftISP) / Driver dev** | `exynos9810_csis.mc_driver_name=qcom-camss` cmdline preserved; not wired in N2.0 |
| Exynos MFC hardware video decode | **Kernel/Driver investigation** | V4L2 M2M MFC stateful decoder needs DT/firmware audit; Clapper ready for GStreamer V4L2 |
| LTE modem (Shannon CP) & GNSS | **Driver development / separate milestone** | Intentionally disabled (`modemmanager.enable = false`) so LTE never blocks graphical startup |
| Pogo-pin accessories & NFC | **DT overlay / Driver investigation** | `gtactive3wifi-nfc.dtso` exists for Wi-Fi model; SM-T575 pogo/NFC unverified |
