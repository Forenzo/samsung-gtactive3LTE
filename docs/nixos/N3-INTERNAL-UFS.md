# Duranium N3 — Internal UFS Installation (SM-T575)

Status: **Implementation & CI build prepared (`hardware_boot_verified=false`)**. Do not treat compilation or offline `debugfs`/`e2fsck` checks as physical boot verification.

> **MMC status:** MicroSD debugging is suspended until NixOS N3 runs reliably from internal UFS. The read-only diagnostic collector is preserved separately on branch `work/duranium-mmc-fix` (`scripts/t575-mmc-diag.sh`).

---

## 1. Storage Architecture

Verified SM-T575 internal layout:

| Device | Size | Role | N3 Action |
|---|---|---|---|
| `/dev/sda` | ~59.6 GiB | Micron MT064GASAO2U21 internal UFS (4096 B sectors) | **Untouched** |
| `/dev/sda31` | ~51.7 GiB | Android `userdata` holding nested 4K-sector GPT | **Untouched** |
| `/dev/loop0p1` | 1 GiB | FAT32 ESP (`partlabel=esp`, `/boot`) | **Additive entry only** |
| `/dev/loop0p2–p5` | — | Alpine system & dm-verity integrity partitions | **Untouched** |
| `/dev/loop0p6` | ~39.9 GiB | LUKS2-encrypted Alpine ext4 root | **Hosts expandable image** |

### Chosen Initial Layout: Loop-Backed Expandable Ext4 Image

N3 installs Duranium NixOS as a sparse, expandable ext4 image at **`/duranium-nixos/nixos-n3.img`** inside the existing LUKS2-encrypted `loop0p6` filesystem (default expanded size **16 GiB**, configurable via `--image-size-gib`, auto-sized with `resize_inode`).

**Advantages:**
- Zero repartitioning of `/dev/sda`, `/dev/sda31`, or the nested `loop0` GPT.
- Inherits the existing LUKS2 encryption of `loop0p6` (no plaintext rootfs on disk, no keys embedded in any CI artifact).
- Instant coexistence and rollback: Alpine stays untouched and remains the default boot entry in `/boot/loader/loader.conf`.
- Fast deployment over USB-C directly from Apple Silicon macOS with zero SD card reader, Wi-Fi, USB host adapter, or Linux VM required.

**Limitations:**
- Double filesystem / loop-device layer (modest overhead on UFS 2.1 with 4K blocks).
- Shares free space on `loop0p6` with Alpine.
- Requires unlocking `loop0p6` during N3 early boot (`cryptsetup` interactive prompt or operator-provided keyfile via `duranium.backing_keyfile=`).

---

## 2. Rootfs Ownership & First-Boot Fix

The N2 ext4 image previously leaked builder UID `1000` / GID `100` onto ~306,184 objects because `mkfs.ext4 -d` copied the unprivileged Nix builder's host ownership.

Fixed in `nix/pkgs/rootfs-image/default.nix`:
- Explicit directory permissions (`0755` on `/`, `/nix`, `/nix/store`, `/etc`, `/var/lib/duranium`, etc.; **`1777` on `/tmp`**; `0644` on `/nix-path-registration`, `/etc/NIXOS`, `/etc/duranium-nixos-release`).
- `mkfs.ext4 -d` wrapped inside **`fakeroot`** with `chown -Rh 0:0 "$root"` and **`-E root_owner=0:0`**.
- **Build-time `debugfs` audit** verifies `/`, `/tmp` (`1777`), `/nix`, `/nix/store`, `/etc`, `/nix-path-registration`, and every direct child under `/`, `/etc`, `/nix/var/nix/profiles`, and `/nix/store` are owned by `0:0` (fails the build immediately on any non-root entry).
- `duranium-nix-register.service` now runs strictly `before = [ "nix-daemon.service" "nix-daemon.socket" ]` and records `/var/lib/duranium/nix-db-registered` only after `nix-store --load-db` succeeds.
- Zero plaintext passwords or private keys are ever baked into the Nix store or image. Optional `--admin-pubkey` stages a **public** key at `/var/lib/duranium/admin_authorized_keys`, installed into `~/.ssh/authorized_keys` (`0600`) by `duranium-provision-admin-key.service` on first boot.

---

## 3. Preserved N2 Environment & Kernel Reuse

`sm-t575-ufs` imports `sm-t575-n2.nix` in full and reuses the **exact same** `kernel-exynos9810-hw-exp` derivation (zero kernel rebuild):
- Phosh, Phoc (`PAN_MESA_DEBUG=noafbc`, `scale=1.5`, reduced motion), Stevia virtual keyboard.
- GNOME Console + `wl-clipboard` terminal clipboard integration.
- Firefox, Ladybird preview, tablet-scaled LibreOffice, Flatpak + portals, GNOME apps.
- Memory Care (`balanced`, ZRAM, MGLRU, `earlyoom`), TuneD, UPower, storage hygiene, optional dev profile, CLI updater.
- USB dual-role and RT5665 headphone audio (TAS2562 speaker remains safely locked by default).
- All required early-boot kernel features (`BLK_DEV_LOOP`, `BLK_DEV_DM`, `DM_CRYPT`, `EXT4_FS`, `VFAT_FS`, `CRYPTO_XTS/AES/SHA256/SHA512`) are already built into `kernel-exynos9810-hw-exp`.

---

## 4. Boot Entry Safety & Recovery

- `boot.loader.systemd-boot.enable = lib.mkForce false` inside `sm-t575-ufs.nix`, so `nixos-rebuild switch` can **never** replace Alpine's systemd-boot binary or overwrite `/boot/loader/loader.conf`.
- Additive files only:
  - `/boot/EFI/duranium-nixos/duranium-nixos-n3/{Image,initrd,exynos9810-gtactive3-otg.dtb}`
  - `/boot/loader/entries/duranium-nixos-n3.conf`
- Alpine remains the default entry in `/boot/loader/loader.conf`.
- Early-boot breadcrumbs are written both to `/dev/kmsg` and persistently to **`/duranium-nixos/boot-trace.log`** inside `loop0p6`, so booting back into Alpine immediately shows where N3 stopped without needing a microSD card, USB host adapter, keyboard, or U-Boot console.

### Rollback (from Alpine)
```sh
rm -f /boot/loader/entries/duranium-nixos-n3.conf
rm -rf /boot/EFI/duranium-nixos/duranium-nixos-n3 /duranium-nixos/nixos-n3.img
```

---

## 5. macOS Apple Silicon USB-C Deployment

Connect the SM-T575 (booted in Alpine with USB NCM SSH active) directly to the MacBook Air M2 via USB-C. No Wi-Fi, SD card reader, or Linux VM is required.

Download and extract the GitHub Actions artifact `duranium-nixos-n3-sm-t575-<RUN_ID>` to a local directory (e.g. `~/Downloads/duranium-n3`).

### Step 1: Read-only preflight (no changes made to tablet)
```sh
export GTA3_CONSOLE_ADDR="<tablet-usb-address>"   # same address used by scripts/tab-ssh
python3 scripts/duranium-ufs-install.py \
  --preflight \
  --artifacts ~/Downloads/duranium-n3
```

### Step 2: Explicit install (requires typing `INSTALL-N3-UFS`, never auto-reboots)
```sh
python3 scripts/duranium-ufs-install.py \
  --install \
  --artifacts ~/Downloads/duranium-n3 \
  --admin-pubkey ~/.ssh/id_ed25519_gta3_usb.pub \
  --image-size-gib 16
```

The installer verifies SHA-256 checksums locally before upload, streams the compressed artifacts with progress/ETA and byte-offset resume, verifies SHA-256 remotely, decompresses directly into `/duranium-nixos/nixos-n3.img`, runs `e2fsck`, expands to 16 GiB via `resize2fs`, installs the additive EFI entry without modifying `loader.conf`, audits `UID:GID 0:0` and `/tmp 1777` via `debugfs`, and prints reboot/rollback instructions without rebooting automatically.

---

## 6. First-Boot Acceptance Checklist (Physical Verification Pending)

- [ ] N3 boots from internal UFS with **no microSD card inserted**.
- [ ] Phosh starts cleanly on internal 1200×1920 display with Stevia virtual keyboard.
- [ ] Admin login, `sudo`, and USB-C SSH from macOS work.
- [ ] `duranium-n3-status` shows `0:0` ownership on `/`, `/tmp` (`1777`), `/nix/store`, `/etc`.
- [ ] `/var/lib/duranium/nix-db-registered` exists; `nix-store --verify` passes.
- [ ] Package install works on-device and `nixos-rebuild` creates/rolls back a generation.
- [ ] Existing firmware present in `/var/lib/firmware` (supplied out-of-tree).
- [ ] Alpine recovery remains selectable and boots by default.
- [ ] Record idle RAM (`MemAvailable`), ZRAM ratio, disk usage (`df -h`), and boot time (`systemd-analyze`).

---

## 7. Phase 2 Migration Plan (Post-Validation Only — Do NOT Run During N3)

Once N3 is physically validated and stable:
1. Back up user data, `/boot`, and LUKS headers off-device.
2. Boot N3 or a RAM recovery environment and verify no Alpine services or data are still needed.
3. Shrink the Alpine root inside `loop0p6` or retire `loop0p2–p5` (keeping `loop0p1` ESP untouched) to allocate a contiguous native ext4 partition (`nixos-t575-native`) inside the nested `loop0` GPT (or new LUKS2 container if full-disk encryption is retained).
4. Copy the live N3 root filesystem via `rsync -aHAX --numeric-ids` directly onto the native partition (zero OS reinstall).
5. Update `duranium.ufsBoot.enable = false`, point `fileSystems."/"` at `/dev/disk/by-label/nixos-t575-native` (or its LUKS mapper), add a new EFI entry pointing to the native partition, validate boot, and only then reclaim the old image.
