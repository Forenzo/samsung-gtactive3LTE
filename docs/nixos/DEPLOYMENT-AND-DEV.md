# Duranium NixOS — Deployment, On-Device Development & Roadmap

> **Verification boundary:** Compilation, Nix evaluation, and offline artifact assembly do **NOT** prove physical boot or hardware behavior on the SM-T575. Do not mark any item physically verified until tested by the project owner on the actual tablet.

## 1. Two Coexisting Bootable Configurations

Both configurations can live **simultaneously** on a 400 GB microSD card with distinct ext4 labels, distinct EFI directories, and distinct `systemd-boot` entries — leaving Android, r39, and r35 recovery untouched.

| Property | **N1 — Stable Migration Baseline (`sm-t575`)** | **Experimental Hardware (`sm-t575-hw-exp`)** |
|---|---|---|
| Kernel package | `kernel-exynos9810` (`t575-r39`, `7.3.0-r39`) | `kernel-exynos9810-hw-exp` (`t575-hw-exp`, `7.3.0-hwexp1`) |
| DTB | `exynos9810-gtactive3.dtb` (`dr_mode="peripheral"`) | `exynos9810-gtactive3-otg.dtb` (`dr_mode="otg"`, `role-switch`) |
| ext4 root label | `nixos-t575` | `nixos-t575-hwexp` |
| EFI entry | `loader/entries/duranium-nixos-n1.conf` | `loader/entries/duranium-nixos-hw-exp.conf` |
| EFI directory | `/EFI/duranium-nixos/duranium-nixos-n1/` | `/EFI/duranium-nixos/duranium-nixos-hw-exp/` |
| USB mode | Peripheral gadget only (recovery/debug link) | Dual-role OTG (USB 2.0 High-Speed; safe `usb-prep`, `gtactive3-usb-recovery`) |
| Audio | r39 baseline (TAS2562 locked) | Deterministic `softdep` + headphone-only UCM2 (`t575-audio-status`; TAS2562 locked) |
| DisplayPort | Disabled | Disabled (`kernel-exynos9810-hw-exp-dp` builds independently) |
| E10+ Speaker | Locked (`t575_tas2562_locked.c`) | Locked by default (`kernel-exynos9810-hw-exp-spk` builds independently, `allow_activation=0`) |
| Dev profile | Not enabled | Optional `duranium.dev.enable = false` default |
| Diagnostics | Standard bring-up tools | Includes `t575-nixos-diag`, `lsscsi`, `sg3_utils`, `cdrtools`, `udftools`, `picocom`, `edid-decode` |

### Independent Optional Kernel Targets (Compile-Test Only)

- `packages.aarch64-linux.kernel-exynos9810-hw-exp-dp`: adds `patches/nixos/0002-drm-exynos9810-dp-scaffold.patch` (`CONFIG_DRM_EXYNOS9810_DP=m`, `enable_hw_access=0`).
- `packages.aarch64-linux.kernel-exynos9810-hw-exp-spk`: swaps in `drv/audio/t575/t575_tas2562_e10_optin.c` (still defaults `allow_activation=0`).

## 2. Deployment & Rollback (Non-Destructive)

1. Verify checksums before copying any artifact:
   ```sh
   sha256sum -c SHA256SUMS
   ```
2. Check `BUILD-MANIFEST.txt` confirms `kernel_version == kernel_moddir == 7.3.0`, `kernel_module_count > 0`, and note `hardware_boot_verified=false`.
3. Write each decompressed ext4 image (`>= 4096 MiB`) **only** to an owner-prepared dedicated partition (recommended: separate partitions on the microSD card; never target `efs`, `sec_efs`, `dtbo`, `vbmeta`, `persistent`, `cpefs`, `BOOT`, or `RECOVERY`):
   ```sh
   # N1 baseline
   zstd -d duranium-nixos-n1-sm-t575-rootfs-ext4.img.zst -o n1.img
   sudo dd if=n1.img of=/dev/<N1_PART> bs=4M status=progress conv=fsync
   sudo e2label /dev/<N1_PART>   # Expect: nixos-t575

   # Experimental hardware
   zstd -d duranium-nixos-hw-exp-sm-t575-rootfs-ext4.img.zst -o hwexp.img
   sudo dd if=hwexp.img of=/dev/<HWEXP_PART> bs=4M status=progress conv=fsync
   sudo e2label /dev/<HWEXP_PART> # Expect: nixos-t575-hwexp
   ```
4. Mount the existing ESP and extract only the additive EFI bundles (never overwrite existing r39/r35 files):
   ```sh
   sudo tar --zstd -xf duranium-nixos-n1-sm-t575-efi-bundle.tar.zst -C <ESP_MOUNTPOINT>
   sudo tar --zstd -xf duranium-nixos-hw-exp-sm-t575-efi-bundle.tar.zst -C <ESP_MOUNTPOINT>
   ```
5. Supply your SSH public key (password login and root SSH are disabled) and optional proprietary runtime firmware in `/var/lib/firmware` (never committed to Git).
6. **Rollback:** Reboot and select the existing default r39 or r35 entry in `systemd-boot`. To remove an experimental entry, delete only its `loader/entries/duranium-nixos-*.conf` file and `/EFI/duranium-nixos/duranium-nixos-*/` directory.

## 3. On-Device Development Guide (`nix/modules/profiles/dev.nix`)

The development profile is **opt-in** (`duranium.dev.enable = false` by default) to keep baseline RAM/storage lean on the 4 GB RAM tablet.

Enable it in a local out-of-tree configuration (e.g. `/etc/nixos/local.nix` importing the repo flake):

```nix
{
  duranium.dev = {
    enable = true;
    includeRust = false; # set true when Rust toolchain is needed
    maxJobs = 1;         # safe default for 4 GB RAM
    cores = 2;           # thermal & RAM headroom on Exynos 9810
    zramMemoryPercent = 50;
    gcOlderThan = "14d";
  };
}
```

### Common On-Device Workflows

- **Test a change temporarily (reverts on reboot):**
  ```sh
  sudo nixos-rebuild test --flake /path/to/repo#sm-t575-hw-exp
  ```
- **Apply persistently (creates a new rollback generation):**
  ```sh
  # Mount /boot deliberately first because N1 keeps /boot noauto,nofail
  sudo mount /boot
  sudo nixos-rebuild switch --flake /path/to/repo#sm-t575-hw-exp
  ```
- **Rollback immediately:**
  ```sh
  sudo nixos-rebuild switch --rollback
  # or select the previous generation in systemd-boot
  ```
- **Configure remote SSH Nix builders** (recommended for heavy C/C++/Rust or kernel builds — use hostnames/aliases, never commit private keys or LAN IPs):
  ```nix
  duranium.dev.remoteBuilders = [
    {
      hostName = "builder-alias";
      system = "aarch64-linux";
      protocol = "ssh-ng";
      sshUser = "nix-builder";
      maxJobs = 4;
      speedFactor = 4;
      supportedFeatures = [ "nixos-test" "benchmark" "big-parallel" ];
    }
  ];
  ```
- **Kernel-independent userspace development:** Edits to `nix/modules/**`, `scripts/**`, or `environment.systemPackages` do **not** alter `kernel-exynos9810.drvPath` or `kernel-exynos9810-hw-exp.drvPath`. Confirm before rebuilding with:
  ```sh
  nix eval --raw .#packages.aarch64-linux.kernel-exynos9810-hw-exp.drvPath
  ```
- **Store cleanup:** Weekly automatic GC retains the last 14 days (`--delete-older-than 14d`). Manual cleanup: `sudo nix-collect-garbage --delete-older-than 7d`.

## 4. Progressive Supervised E10+ Speaker Test Plan

Building directly on Nov 23's verified audible results (E9: `501.4 ms`, E10: `2.005 s`, both exit 0 with `GPM40-0` LOW):

| Stage | `max_session_ms` | Stream | Pass Criteria | Abort / Lockout Criteria |
|---|---|---|---|---|
| **0 (Default)** | N/A | `hw:0,1` open | Returns `-EPERM`; `allow_activation=N`; `GPM40-0` LOW; RT5665 `hw:0,0` works | Any unexpected sound or I2C activity |
| **1 (Baseline parity)** | `2000` | 4 s quiet 48 kHz `S32_LE` stereo | Clean cutoff ~2 s, `state=off`, `fault_latched=0`, `completed=1` | Non-zero `fault_latched`, click/pop, distortion, thermal rise |
| **2 (Early abort)** | `2000` | Ctrl-C at ~500 ms | Immediate silence, `state=off`, `aborted=1`, `fault_latched=0`, clean second open works | Delayed cutoff > 100 ms or stuck active |
| **3 (Sequential)** | `2000` | 3 back-to-back opens (5 s rest between) | `completed=3`, `fault_latched=0`, speaker cool to touch | Any I2C error, clock loss, or `LIVE/LATCH` bit set |
| **4 (Extended bounded)** | `5000` (hard cap) | 7 s quiet test PCM | Clean cutoff ~5 s, `state=off`, `fault_latched=0`, RT5665 unaffected | Do **not** raise past 5000 ms or gain above `AMP_LEVEL=0x00` / `-45 dB` DVC without separate hardware review |

## 5. Passive Diagnostic Collection

Run the strictly read-only collector on the tablet and attach the generated timestamped file when reporting results:

```sh
sudo t575-nixos-diag /tmp
# or from repo checkout:
sudo bash scripts/t575-nixos-diag.sh /tmp
```

## 6. Subsequent Milestones (After N1 Physical Boot Verification)

1. Restore **Phosh and Phoc** (milestone N2: flip `duranium.phosh.enable` assertion once N1 headless boot is confirmed).
2. Enable live **on-device development** (`duranium.dev.enable = true`) with remote SSH builder if desired.
3. Implement **Duranium Memory Care** profiles (tuned ZRAM/PSI/earlyoom/compositor limits for 4 GB RAM).
4. Integrate verified **r40 power management** improvements (PPMU/BTS/devfreq/runtime PM from `work/r40-antigravity-power` once hardware-reviewed).
5. Restore **suspend/resume (`s2idle`)** functionality and USB resume verification.
6. Complete **native DisplayPort** support after stock SM-T575 DTBO inspection.
