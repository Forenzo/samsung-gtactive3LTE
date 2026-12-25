# SM-T575 Duranium NixOS N1 — Hardware Test & Rollback Procedure

> **Status:** Offline architecture / CI packaging only. **Physical boot on SM-T575 has NOT been tested or verified.**
> Follow this guide only after a successful `t575-nixos-build` CI run produces verified artifacts and checksums, and after owner review.

## Safety Invariants (Preserved)

- **Boot chain unchanged:**
  `Samsung S-Boot → uniLoader → U-Boot → systemd-boot → Linux`
- **No automatic partitioning or formatting:** Nothing in `flake.nix`, `nix/`, or CI partitions or formats any physical device.
- **Protected Samsung partitions (never touch):** `efs`, `sec_efs`, `dtbo`, `vbmeta`, `persistent`, `cpefs`.
- **Verified baselines preserved:** Keep your existing Alpine/Duranium r39 entry, r35 recovery installation, and Android partition backups untouched.
- **Experimental entry only:** The N1 EFI bundle uses a dedicated path (`/EFI/duranium-nixos/duranium-nixos-n1/`) and a separate loader entry (`loader/entries/duranium-nixos-n1.conf`) sorted last (`sort-key z-duranium-nixos-experimental`) so the default boot entry does **not** change automatically.

## Prerequisites

1. Download the artifact bundle from a completed `t575-nixos-build` workflow run:
   - `duranium-nixos-n1-sm-t575-efi-bundle.tar.zst`
   - `duranium-nixos-n1-sm-t575-rootfs-ext4.img.zst`
   - `Image-exynos9810`, `exynos9810-gtactive3.dtb`, `modules-exynos9810.tar.zst`
   - `BUILD-MANIFEST.txt`, `SHA256SUMS`
2. Verify checksums locally before copying anything:
   ```sh
   sha256sum -c SHA256SUMS
   ```
3. Confirm `BUILD-MANIFEST.txt` reports matching `kernel_version` and `kernel_moddir` (`7.3.0`).
4. Confirm you have a separate SSH public key ready (N1 disables password auth and root SSH login). Note that the default flake builds with `duranium.admin.authorizedKeys = [ ]`; supply your public key via an out-of-tree override module **before** expecting SSH access, or mount the ext4 image offline to place `~/.ssh/authorized_keys` (owned by the `duranium` user, mode `0600`) and verify permissions.
5. Prepare proprietary runtime firmware **outside Git** (never commit blobs):
   - Copy your tablet's legally obtained Broadcom Wi-Fi/BT firmware files (`brcmfmac4375b1-pcie.samsung,gtactive3wifi.*`, `BCM.samsung,gtactive3.hcd`) into `/var/lib/firmware` on the target ext4 filesystem if testing wireless.

## Non-Destructive Installation (Target: Dedicated ext4 Test Partition / Volume)

Recommended first trial target: a **separate ext4 partition** on external microSD (safest — zero writes to internal UFS `userdata`) or a dedicated non-Android test partition explicitly prepared by the owner.

1. Confirm target block device identity twice (e.g. `lsblk -o NAME,SIZE,LABEL,PARTLABEL,MODEL`). **Never** target `efs`, `sec_efs`, `dtbo`, `vbmeta`, `persistent`, `cpefs`, `BOOT`, or `RECOVERY`.
2. Decompress the image locally (example uses a file path — double-check `/dev/<TARGET_PART>` yourself):
   ```sh
   zstd -d duranium-nixos-n1-sm-t575-rootfs-ext4.img.zst -o duranium-nixos-n1-sm-t575-rootfs-ext4.img
   ```
3. Write the ext4 image to the owner-chosen dedicated test partition (must be ≥ 4096 MiB):
   ```sh
   # Verify /dev/<TARGET_PART> manually before running!
   sudo dd if=duranium-nixos-n1-sm-t575-rootfs-ext4.img of=/dev/<TARGET_PART> bs=4M status=progress conv=fsync
   sudo e2label /dev/<TARGET_PART>   # Expect: nixos-t575
   ```
4. Mount the existing **ESP** (without overwriting existing Alpine/r39 or r35 files) and extract **only** the additive N1 EFI bundle:
   ```sh
   sudo tar --zstd -xf duranium-nixos-n1-sm-t575-efi-bundle.tar.zst -C <ESP_MOUNTPOINT>
   ```
   Verify only these new paths were added:
   - `<ESP_MOUNTPOINT>/EFI/duranium-nixos/duranium-nixos-n1/Image`
   - `<ESP_MOUNTPOINT>/EFI/duranium-nixos/duranium-nixos-n1/initrd`
   - `<ESP_MOUNTPOINT>/EFI/duranium-nixos/duranium-nixos-n1/exynos9810-gtactive3.dtb`
   - `<ESP_MOUNTPOINT>/loader/entries/duranium-nixos-n1.conf`
   Verify all existing r39/r35 entries under `<ESP_MOUNTPOINT>/loader/entries/` are unchanged.
5. Note on first-boot Nix DB registration: the image includes a one-shot `duranium-nix-register.service` that automatically runs `nix-store --load-db < /nix-path-registration` on first boot (when `/nix-path-registration` is present) and then removes the marker so `nixos-rebuild` works on-device.

## Boot Verification Checklist (N1)

Select **"Duranium NixOS N1 (SM-T575 Experimental)"** manually from the `systemd-boot` menu:

- [ ] U-Boot hands off to `systemd-boot` and menu lists the separate N1 entry alongside untouched r39/r35 entries.
- [ ] Kernel `Image` + `exynos9810-gtactive3.dtb` boots with `clk_ignore_unused pd_ignore_unused regulator_ignore_unused exynos9810_c2=0`.
- [ ] Initrd loads UFS/MMC modules and discovers `LABEL=nixos-t575` ext4 root read-write.
- [ ] `systemd` reaches `multi-user.target` without emergency shell.
- [ ] `uname -r` matches module directory under `/run/booted-system/kernel-modules/lib/modules/`.
- [ ] `systemctl status gtactive3-usb-prep` succeeds and USB debug link initializes safely.
- [ ] SSH key-only login works (password login and root SSH remain refused).
- [ ] Diagnostic tools present (`lsblk`, `ip`, `iw`, `i2cdetect`, `evtest`, `lsof`, `nixos-rebuild`).
- [ ] Confirm no graphical desktop starts (`services.xserver.enable = false`).

## NixOS Generations & Rollback Under U-Boot + systemd-boot

- Because U-Boot EFI does not provide writable NVRAM variables, `boot.loader.efi.canTouchEfiVariables = false` is set.
- `systemd-boot` reads loader entries directly from `<ESP>/loader/entries/`.
- For N1, `nixos-rebuild switch` updates the system profile in `/nix/var/nix/profiles/system` and keeps up to `configurationLimit = 5` generations (when `/boot` is mounted writable).
- **Important N1 limitation:** Initial N1 sets `/boot` to `noauto,nofail` so a read-only/unmounted ESP cannot block boot. Before running `nixos-rebuild boot` on-device, mount `/boot` deliberately (`sudo mount /boot`) and verify free ESP space. Until hardware validation confirms U-Boot's `systemd-boot` generation menu reliably selects older NixOS entries, keep the manual r39/r35 entries intact as the primary recovery path.

## Instant Rollback

1. **Boot-level rollback (zero writes):** Reboot and do not select the experimental N1 entry; `systemd-boot` continues booting your existing default r39/Alpine entry (or r35 recovery).
2. **Full cleanup of the experimental entry:** From Alpine/r39 or a host with the ESP mounted:
   ```sh
   sudo rm -f <ESP_MOUNTPOINT>/loader/entries/duranium-nixos-n1.conf
   sudo rm -rf <ESP_MOUNTPOINT>/EFI/duranium-nixos/duranium-nixos-n1
   ```
3. Erase or repurpose only the dedicated N1 test partition if desired. Android partitions, r39, and r35 remain unaffected.
