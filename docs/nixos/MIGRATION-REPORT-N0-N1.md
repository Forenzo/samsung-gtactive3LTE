# Duranium NixOS Migration Report — N0 / N1

> **Status:** Architecture, flake locking, pure Nix evaluation, kernel-decoupling verification, GitHub Actions CI workflows, and documentation are complete on branch `work/duranium-nixos`.
> **Full ARM64 closure/kernel/rootfs image build:** Prepared for native ARM64 GitHub Actions runner (`.github/workflows/t575-nixos-build.yml`, not yet executed remotely).
> **Physical SM-T575 hardware boot:** **NOT tested or verified.**

## 1. Branch & Baseline Audit

| Branch | Commit | Date | Role |
|---|---|---|---|
| `work/t575-power-r40-ect` | `53c28e24` | 2026-12-18 | **Selected base** for `work/duranium-nixos` (newest primary development branch; contains r39 and r40 ECT tools) |
| `work/t575-power-1.1` | `3d1d7363` | 2026-12-12 | Verified r39 baseline (confirmed ancestor of `work/t575-power-r40-ect`) |
| `work/t575-upstream-sync-20261125` | `a5f79a02` | 2026-11-25 | Upstream sync (confirmed ancestor of `work/t575-power-r40-ect`) |
| `work/r40-antigravity-power` | `1f618435` | 2026-12-20 | Unmerged draft PR #7 (opt-in r40 PPMU/BTS/devfreq/runtime-PM patches); kept isolated and not folded into N0/N1 base |
| `main` | `4d2ec79d` | 2026-11-24 | Older branch (not ancestor of `work/t575-power-r40-ect`) |
| `work/t575-phosh-convergence` | `0fa606d6` | 2026-11-24 | Older Phosh convergence branch |
| `work/t575-native-install` | `651c7354` | 2026-11-24 | Older native-install branch |

All existing Alpine/postmarketOS packages, `pmos/aports/`, recovery tooling, r39 baseline, and r35 recovery references remain untouched. `ci/t575-aport-checksums.py` and `ci/t575-phosh-preflight.py source` both pass unchanged.

## 2. Upstream Reference & Licensing

- **Upstream repository:** `https://github.com/vanilla-mobile-nixos/vanilla-mobile-nixos`
- **Pinned revision:** `f44a57a3b77fa6b94b82a1e689795c10e0cb8aa1` (2026-12-21, locked in `flake.lock`)
- **License:** MIT License (`LICENSE.md` in upstream)
- **Pinned `nixpkgs`:** `https://releases.nixos.org/nixos/unstable/nixos-27.05pre1143916.23bf3288d87f/nixexprs.tar.zst` (same revision as upstream `flake.lock`: `23bf3288d87fd6d46b0f2ef6e7050b770839f5d6`)

### Selectively Reused Patterns vs. Skipped Components

| Upstream Component | Decision | Rationale |
|---|---|---|
| `modules/nixos/vanilla-mobile/deviceInfo.nix` | **Adapted** → `nix/modules/vendors/samsung.nix` | Clean reusable option schema (`name`, `codename`, `manufacturer`, `soc`, `models`, `dtb`, `imageSectorSize`, screen dimensions, protected partitions) |
| `modules/nixos/vanilla-mobile/uboot.nix` | **Adapted** → `nix/modules/vendors/samsung.nix` & `nix/modules/boot/duranium-efi.nix` | `boot.loader.efi.canTouchEfiVariables = false` + `systemd-boot` defaults |
| `modules/nixos/vanilla-mobile/power-management.nix` | **Partial** → `nix/modules/common/base.nix` | Reused UPower threshold defaults; intentionally omitted `services.tlp.enable` to avoid conflicting with Exynos/TuneD rules |
| `pkgs/linux-kernel/default.nix` pattern | **Reused** → `flake.nix` | Exposes `kernel-exynos9810-configfile` separately for cache/sysctl separation |
| `modules/nixos/vanilla-mobile/cache.nix` | **Pattern only** → `docs/nixos/CACHING.md` | Documented optional Cachix setup; did NOT blindly trust upstream's SDM845 cache key |
| `modules/nixos/vanilla-mobile/default.nix` | **Skipped** | Unconditionally injects `hyprgrass` overlay, `plymouth`/`unl0kr`, and Qualcomm `fastrpc-*` udev rules |
| `modules/nixos/usb-gadget.nix` | **Skipped (for N0/N1)** | Hardcodes network address literals; Exynos USB bring-up also requires `gtactive3wifi-usb-prep` clock gates & MAX77705 switch |
| SDM845 kernel, `hexagonrpcd`, `rmtfs`, `tqftpserv`, `q6voiced`, `msm-modem-uim-selection`, Qualcomm firmware | **Skipped** | Qualcomm-specific; irrelevant to Exynos 9810 |
| `examples/desktopEnvironments/phosh/starter.nix` | **Deferred (N2)** | Graphical desktop prohibited until headless N1 boot is verified on SM-T575 |
| `examples/diskoConfigs/ext4.nix` | **Pattern only** → `nix/pkgs/rootfs-image/default.nix` | Uses offline ext4 image labeled `nixos-t575` instead of auto-partitioning physical storage |

## 3. NixOS Architecture (Conventional NixOS, Zero Patch Duplication)

```text
flake.nix / flake.lock              # Pinned nixpkgs + vanilla-mobile-nixos (aarch64-linux)
nix/
  pkgs/
    linux-exynos9810/default.nix    # Independent Linux 7.3.0 r39 kernel using existing APKBUILD patches/config via scoped lib.fileset
    gtactive3-usb-prep/default.nix  # Builds existing gtactive3wifi-usb-prep.c directly from samsung-gtactive3-common
    rootfs-image/default.nix        # Offline 4K-block ext4 rootfs image builder (LABEL=nixos-t575)
    efi-boot-bundle/default.nix     # Additive systemd-boot bundle (separate entry + SHA256SUMS)
  modules/
    common/base.nix                 # Headless N0/N1 userspace (systemd, Nix+flakes, key-only SSH, NM, diag tools, Phosh N2 assertion)
    vendors/samsung.nix             # Samsung deviceInfo schema, canTouchEfiVariables=false, /var/lib/firmware
    soc/exynos9810.nix              # Independent kernel pkg, verified cmdline guards, initrd storage modules, usb-prep, s2idle-off, brcmfmac sleep hook
    devices/gtactive3-common.nix    # Shared SM-T575/SM-T570 (1200x1920, 4096B sector, wlan-efs-mac, battery care 80/85, proximity)
    devices/sm-t575.nix             # SM-T575 LTE specialization (exynos9810-gtactive3.dtb, ModemManager forced off for N1)
    devices/sm-t570.nix             # Future SM-T570 Wi-Fi skeleton (exynos9810-gtactive3wifi.dtb)
    boot/duranium-efi.nix           # Preserves S-Boot -> uniLoader -> U-Boot -> systemd-boot -> Linux; ext4 root; first-boot nix-store registration
```

### Independent Kernel Packaging & Verified Provenance

- **Upstream Linux base:** `torvalds/linux` `f47d223627f80cb7a1eb14c585fe6cb35de5e984` (SHA-512 verified from `APKBUILD`).
- **Patches applied (`--fuzz=0`, referenced directly from `pmos/aports/device/testing/linux-postmarketos-exynos9810/`):**
  `gtactive3.patch`, `0156-rtc-s5m-S2MPS18-RTC-over-ACPM-Exynos-9810.patch`, `t575-gpu-first-desktop.patch`, `t575-rt5665-calibration-recovery.patch`, `t575-s2idle-wfi.patch`, `t575-power-management.patch`, `t575-r36-transition.patch`, `t575-r38-power.patch`, `t575-r39-power.patch`.
- **Additional in-tree injections mirrored from `APKBUILD` `prepare()`:** `gtactive3lte_transport64.c`, `t575_tas2562_locked.c`, `t575-headphones.dtsi`.
- **Config:** `config-postmarketos-exynos9810.aarch64` (uncompressed `Image`, `exynos9810-gtactive3.dtb` and `exynos9810-gtactive3wifi.dtb`, `CONFIG_EFI_STUB=y`, `CONFIG_EXT4_FS=y`, `CONFIG_SCSI=y`, `CONFIG_BLK_DEV_SD=y`, UFS/MMC as modules).
- **Version match:** `version = "7.3.0"`, `modDirVersion = "7.3.0"` (tarball build without `.git`).

## 4. Boot Infrastructure & Rollback Analysis

- Existing chain preserved verbatim: `Samsung S-Boot → uniLoader → U-Boot → systemd-boot → Linux`.
- Additive experimental EFI loader entry: `/loader/entries/duranium-nixos-n1.conf` pointing to `/EFI/duranium-nixos/duranium-nixos-n1/{Image,initrd,exynos9810-gtactive3.dtb}`.
- Leaves existing Alpine/r39 and r35 recovery entries untouched (`sort-key z-duranium-nixos-experimental`).
- Writable ext4 root filesystem discovered by `LABEL=nixos-t575` (`4096`-byte block size matching UFS logical sectors).
- `/boot` mount configured as `noauto,nofail` during N1 bring-up so a read-only or externally managed ESP never blocks boot.
- Automatic first-boot Nix DB registration via `duranium-nix-register.service` when `/nix-path-registration` exists.
- Generations capped at `configurationLimit = 5`; see `docs/nixos/HARDWARE-TEST-AND-ROLLBACK.md`.

## 5. GitHub Actions & Binary Caching

- **Repository eligibility:** `Forenzo/samsung-gtactive3LTE` is `PUBLIC`, enabling free native ARM64 GitHub-hosted runners (`ubuntu-24.04-arm`, already proven in `.github/workflows/t575-power-development.yml`).
- **Build workflow:** `.github/workflows/t575-nixos-build.yml` (`workflow_dispatch` only; builds kernel, configfile, toplevel, initrd, EFI bundle, and optional compressed ext4 rootfs image; generates `BUILD-MANIFEST.txt` and `SHA256SUMS`; uploads artifacts; optional Cachix integration without committing secrets). Fallback strategy for non-ARM64 runners (`ubuntu-24.04` + binfmt/cross) is documented in the workflow header.
- **Validation workflow:** `.github/workflows/t575-nixos-check.yml` (lightweight pure-eval PR/push check scoped via `paths:` filter — avoids full builds on minor commits).
- **Caching guide:** `docs/nixos/CACHING.md` (official `cache.nixos.org` + optional free-tier Cachix + self-hosted alternative).

## 6. Verification Performed (Local x86_64 VM with Nix 2.36.1)

### Genuine `flake.lock` & Full Derivation Evaluation

All 12 outputs evaluated cleanly (exit code 0):

| Output | Evaluated Derivation Path |
|---|---|
| `packages.aarch64-linux.kernel-exynos9810` | `/nix/store/khlpvjrvls86vf6rcwn1lygizgzslmm1-linux-exynos9810-t575-r39-7.3.0-r39.drv` |
| `packages.aarch64-linux.kernel-exynos9810-configfile` | `/nix/store/lhb9mhf2k3ha7pgasnr60vpafhb44fy0-linux-exynos9810-configfile.drv` |
| `packages.aarch64-linux.gtactive3-usb-prep` | `/nix/store/y0ap5p3wgq746ghc4r9f3jmxm2i12kbz-gtactive3-usb-prep-0.1.0.drv` |
| `packages.aarch64-linux.dtb-gtactive3` | `/nix/store/fs2sv9iv7fimr3ip5xa1x7dnnh0957s3-exynos9810-gtactive3.dtb.drv` |
| `packages.aarch64-linux.dtb-gtactive3wifi` | `/nix/store/f8skc4sng8wmxsvajqnvxlvn0hm8arzy-exynos9810-gtactive3wifi.dtb.drv` |
| `packages.aarch64-linux.toplevel-sm-t575` | `/nix/store/83mz8n18ma27jvqggsmdyip90668d6a7-nixos-system-duranium-t575-27.05.19800101.dirty.drv` |
| `packages.aarch64-linux.initrd-sm-t575` | `/nix/store/h6aq316gxh5lql3gc9z5app9d10cczcy-initrd-linux-exynos9810-t575-r39-7.3.0-r39.drv` |
| `packages.aarch64-linux.efi-boot-bundle-sm-t575` | `/nix/store/dj4j8fvvcm0xf3z7hb6d4pl4r9wbfpmk-duranium-efi-bundle-duranium-nixos-n1.drv` |
| `packages.aarch64-linux.rootfs-sm-t575-ext4` | `/nix/store/d8nnydch19zx9li9gncva2qc36pigq16-duranium-nixos-t575-ext4-27.05.19800101.dirty.img.drv` |
| `checks.aarch64-linux.eval-sm-t575-kernel-matches` | `/nix/store/lml1513miql5z4s484vi1yk29kn77x5f-check-t575-eval.drv` |
| `nixosConfigurations.sm-t570` (`dtb`) | `exynos/exynos9810-gtactive3wifi.dtb` |

### Key Verified Configuration Properties (`sm-t575`)

- `boot.kernelPackages.kernel.version` == `modDirVersion` == `"7.3.0"`
- `hardware.deviceTree.name` == `"exynos/exynos9810-gtactive3.dtb"`
- `fileSystems."/".fsType` == `"ext4"`, `device` == `"/dev/disk/by-label/nixos-t575"`
- `boot.loader.efi.canTouchEfiVariables` == `false`
- `services.xserver.enable` == `false`, `duranium.phosh.enable` == `false`
- `networking.modemmanager.enable` == `false`
- `boot.kernelParams` retains `clk_ignore_unused`, `pd_ignore_unused`, `regulator_ignore_unused`, `exynos9810_c2=0`, `exynos9810_cpucl1.enable=0x43`, `exynos9810_dsim_bl.power_off_level=3`, `firmware_class.path=/var/lib/firmware`, and a single `loglevel=7` (fixed trailing NixOS `loglevel=4` override).
- `boot.initrd.includeDefaultModules = false` removes 26 irrelevant x86/PCI/SATA modules, retaining Exynos UFS/MMC/USI/I2C/HID modules (`phy_samsung_ufs`, `ufshcd_core`, `ufshcd_pltfrm`, `ufs_exynos`, `mmc_core`, `mmc_block`, `dw_mmc`, `dw_mmc_pltfm`, `dw_mmc_exynos`, `exynos_usi`, `i2c_exynos5`, `hid_generic`, `usbhid`).

### Userspace-Only Kernel Invariance Test (Passed)

Temporarily adding `pkgs.file` to `nix/modules/common/base.nix`:
- `kernel-exynos9810.drvPath` before: `/nix/store/khlpvjrvls86vf6rcwn1lygizgzslmm1-linux-exynos9810-t575-r39-7.3.0-r39.drv`
- `kernel-exynos9810.drvPath` after:  `/nix/store/khlpvjrvls86vf6rcwn1lygizgzslmm1-linux-exynos9810-t575-r39-7.3.0-r39.drv` (**UNCHANGED**)
- `toplevel.drvPath` before: `/nix/store/83mz8n18ma27jvqggsmdyip90668d6a7-nixos-system-duranium-t575-27.05.19800101.dirty.drv`
- `toplevel.drvPath` after:  `/nix/store/7yi7h3cyi6i8hpxqxzbgapkrpjcbnwd9-nixos-system-duranium-t575-27.05.19800101.dirty.drv` (**CHANGED**)

### Repository & Hygiene Checks

- `ci/t575-aport-checksums.py`: PASS
- `ci/t575-phosh-preflight.py source`: PASS
- Ruby `YAML.load_file` on both new workflow files: PASS
- IP literal scan across all 16 new files: 0 hits

## 7. Known Blockers, Risks & Open Items

1. **First native ARM64 build not yet run:** Trigger `.github/workflows/t575-nixos-build.yml` manually on `work/duranium-nixos` to compile the kernel/initrd/closure/ext4 image and verify `SHA256SUMS`, build duration, and artifact sizes. Possible first-build tweak: `linuxManualConfig` with `config-postmarketos-exynos9810.aarch64` may emit unused-option or `olddefconfig` warnings under NixOS's kernel builder or require `KBUILD_BUILD_VERSION` / `installFlags` tuning for uncompressed `Image` and `dtbs`.
2. **Real `systemd-boot` `devicetree` + `root=fstab` interaction:** Verify during the first physical N1 boot that U-Boot's `systemd-boot` loads `exynos9810-gtactive3.dtb` and that NixOS stage-1 discovers `LABEL=nixos-t575` cleanly (UFS modules loaded in time before root mount).
3. **`CONFIG_RTC_DRV_S3C=y` note:** Observed still set to `=y` in `config-postmarketos-exynos9810.aarch64` even though APKBUILD comments note the SoC RTC loses time on power-off; left untouched in N0/N1 to match the verified r39 config.
4. **USB debug link & Wi-Fi/BT firmware:** `gtactive3-usb-prep` is packaged and wired as a systemd unit, but physical enumeration under NixOS systemd has not been tested. Proprietary Broadcom firmware must be staged externally in `/var/lib/firmware`.
5. **No SSH public key committed:** Supply `duranium.admin.authorizedKeys` out-of-tree (or populate `~/.ssh/authorized_keys` offline on the ext4 image) before attempting SSH login.
6. **Cachix secrets:** Optional; must be created/configured by the repository owner (`CACHIX_CACHE_NAME`, `CACHIX_AUTH_TOKEN`).
7. **N2 Phosh milestone (future):** Keep `duranium.phosh.enable = false` until N1 headless boot, SSH, storage, and display console are verified on physical SM-T575 hardware. Note that `docs/SM-T575-PLASMA-BOOT-ARCHITECTURE.md` also documents owner interest in Plasma Mobile; N2 desktop choice should be confirmed before enabling a compositor.
8. **PR #7 (`work/r40-antigravity-power`) integration:** Once PR #7 is reviewed and merged into the primary kernel branch, updating the patch list in `nix/pkgs/linux-exynos9810/default.nix` will expose the opt-in r40 patches cleanly on NixOS as well.
