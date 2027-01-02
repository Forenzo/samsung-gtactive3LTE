{ config, lib, pkgs, ... }:

let
  cfg = config.duranium.ufsBoot;
in
{
  imports = [
    ./sm-t575-n2.nix
  ];

  options.duranium.ufsBoot = {
    enable = lib.mkEnableOption "Internal UFS loop-backed ext4 boot inside existing LUKS2 userdata";

    imagePath = lib.mkOption {
      type = lib.types.str;
      default = "/duranium-nixos/nixos-n3.img";
      description = ''
        Path to the expandable NixOS ext4 image inside the unlocked LUKS2
        backing filesystem (loop0p6). Overridable via kernel cmdline
        duranium.img_path=<path>.
      '';
    };

    backingMapperName = lib.mkOption {
      type = lib.types.str;
      default = "duranium_backing";
      description = "Device-mapper name for the unlocked LUKS2 backing partition.";
    };

    backingUuid = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Optional LUKS2 UUID of the backing partition (e.g. loop0p6). Never
        contains encryption keys. Overridable via duranium.backing_uuid=<uuid>.
      '';
    };

    defaultTargetImageGiB = lib.mkOption {
      type = lib.types.int;
      default = 16;
      description = "Recommended expanded image size on internal UFS (installed by macOS utility).";
    };
  };

  config = lib.mkMerge [
    {
      duranium.ufsBoot.enable = lib.mkDefault true;
    }
    (lib.mkIf cfg.enable {
    # N3 coexists on the existing nested 4K-sector GPT inside /dev/sda31
    # (Android userdata -> loop0 -> loop0p6 LUKS2 -> duranium-nixos/nixos-n3.img).
    # Distinct label and EFI entry keep Alpine, r39, and r35 untouched.
    duranium.boot = {
      rootLabel = lib.mkOverride 40 "nixos-t575-n3";
      entryName = lib.mkOverride 40 "duranium-nixos-n3";
      entryTitle = lib.mkOverride 40 "Duranium NixOS N3 (SM-T575 Internal UFS)";
      dtbVariant = lib.mkOverride 40 "gtactive3-otg";
    };

    # CRITICAL SAFETY: never allow `nixos-rebuild switch` to replace the shared
    # Alpine systemd-boot binary or overwrite /boot/loader/loader.conf!
    # N3 installs its additive EFI bundle strictly under
    #   /boot/EFI/duranium-nixos/duranium-nixos-n3/
    #   /boot/loader/entries/duranium-nixos-n3.conf
    boot.loader.systemd-boot.enable = lib.mkForce false;
    boot.loader.grub.enable = lib.mkForce false;

    # Mount the nested ESP only on-demand/nofail so stage-2 always boots even
    # if the ESP is managed externally or kept read-only during validation.
    fileSystems.${config.duranium.boot.efiMountPoint} = lib.mkForce {
      device = "/dev/disk/by-partlabel/esp";
      fsType = "vfat";
      options = [ "fmask=0077" "dmask=0077" "noauto" "nofail" ];
    };

    # Explicit root filesystem backed by the loop-attached ext4 image inside
    # the unlocked LUKS2 backing volume.
    fileSystems."/" = lib.mkForce {
      device = "/dev/disk/by-label/nixos-t575-n3";
      fsType = "ext4";
      options = [ "rw" "noatime" ];
      neededForBoot = true;
    };

    # Default kernel cmdline flags (overridable in systemd-boot entry or "e").
    # Note: zero encryption keys or passwords are ever embedded here.
    boot.kernelParams = [
      "duranium.img_path=${cfg.imagePath}"
      "duranium.backing_name=${cfg.backingMapperName}"
      "duranium.root_label=${config.duranium.boot.rootLabel}"
    ] ++ lib.optional (cfg.backingUuid != null) "duranium.backing_uuid=${cfg.backingUuid}";

    # Include tools needed in NixOS systemd stage-1 initrd to expose the
    # 4K-sector nested GPT on /dev/sda31, unlock LUKS2, mount the backing
    # ext4, and loop-attach the NixOS rootfs image.
    # (BLK_DEV_LOOP, BLK_DEV_DM, DM_CRYPT, EXT4_FS, VFAT_FS, CRYPTO_XTS/AES/
    # SHA256/SHA512 are all built into kernel-exynos9810-hw-exp.)
    boot.initrd.systemd.initrdBin = [
      pkgs.coreutils
      pkgs.cryptsetup
      pkgs.e2fsprogs
      pkgs.gnugrep
      pkgs.util-linux
    ];

    # Early-boot systemd stage-1 service for nested UFS -> loop0 -> LUKS2 -> nixos-n3.img.
    # Writes persistent trace breadcrumbs to /dev/kmsg and (once mounted rw)
    # to <backing>/duranium-nixos/boot-trace.log for Alpine-side diagnostics.
    boot.initrd.systemd.services.duranium-ufs-root-setup = {
      description = "Attach internal UFS nested GPT, unlock LUKS2 backing FS, and loop-attach N3 rootfs";
      unitConfig = {
        DefaultDependencies = false;
      };
      after = [ "local-fs-pre.target" "systemd-modules-load.service" "systemd-udevd.service" ];
      before = [ "sysroot.mount" "initrd-root-device.target" ];
      wantedBy = [ "initrd-root-device.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        StandardInput = "tty-force";
        StandardOutput = "journal+console";
        StandardError = "journal+console";
        TimeoutStartSec = "0";
      };
      script = ''
        set -u
        n3_log() {
          echo "duranium-n3-initrd: $*" > /dev/kmsg 2>/dev/null || true
          echo "duranium-n3-initrd: $*"
        }

        img_path="${cfg.imagePath}"
        backing_name="${cfg.backingMapperName}"
        backing_uuid="${if cfg.backingUuid != null then cfg.backingUuid else ""}"
        root_label="${config.duranium.boot.rootLabel}"
        backing_keyfile=""

        for param in $(cat /proc/cmdline); do
          case "$param" in
            duranium.img_path=*) img_path="''${param#duranium.img_path=}" ;;
            duranium.backing_name=*) backing_name="''${param#duranium.backing_name=}" ;;
            duranium.backing_uuid=*) backing_uuid="''${param#duranium.backing_uuid=}" ;;
            duranium.root_label=*) root_label="''${param#duranium.root_label=}" ;;
            duranium.backing_keyfile=*) backing_keyfile="''${param#duranium.backing_keyfile=}" ;;
          esac
        done

        n3_log "waiting for internal UFS userdata partition..."
        userdata_dev=""
        for i in $(seq 1 60); do
          if [ -b /dev/disk/by-partlabel/userdata ]; then
            userdata_dev="/dev/disk/by-partlabel/userdata"
            break
          fi
          if [ -b /dev/sda31 ]; then
            userdata_dev="/dev/sda31"
            break
          fi
          sleep 0.5
        done
        if [ -z "$userdata_dev" ]; then
          n3_log "ERROR: neither /dev/disk/by-partlabel/userdata nor /dev/sda31 appeared"
          exit 1
        fi
        n3_log "found userdata backing device: $userdata_dev"

        # Expose nested 4K-sector GPT (Micron MT064GASAO2U21 UFS uses 4096 B sectors).
        nested_loop=""
        for ld in /dev/loop[0-9]*; do
          [ -b "$ld" ] || continue
          if [ -b "''${ld}p6" ] || [ -b "''${ld}p1" ]; then
            nested_loop="$ld"
            break
          fi
        done
        if [ -z "$nested_loop" ]; then
          nested_loop="$(losetup -f --show --sector-size 4096 -P "$userdata_dev" 2>/dev/null || true)"
          if [ -z "$nested_loop" ]; then
            n3_log "ERROR: losetup --sector-size 4096 -P $userdata_dev failed"
            exit 1
          fi
          partx -u "$nested_loop" 2>/dev/null || true
          udevadm trigger --subsystem-match=block 2>/dev/null || true
          udevadm settle --timeout=10 2>/dev/null || true
        fi
        n3_log "nested GPT loop device: $nested_loop"

        # Wait for nested partitions (e.g. loop0p6).
        backing_dev=""
        for i in $(seq 1 40); do
          if [ -n "$backing_uuid" ]; then
            cand="$(blkid -U "$backing_uuid" 2>/dev/null || true)"
            if [ -n "$cand" ] && [ -b "$cand" ]; then
              backing_dev="$cand"
              break
            fi
          fi
          if [ -b "''${nested_loop}p6" ]; then
            backing_dev="''${nested_loop}p6"
            break
          fi
          sleep 0.5
        done
        if [ -z "$backing_dev" ]; then
          n3_log "ERROR: could not locate LUKS2 backing partition on $nested_loop"
          exit 1
        fi
        n3_log "backing partition: $backing_dev"

        # Unlock LUKS2 if encrypted; no keys are embedded in this image.
        if blkid -p -o value -s TYPE "$backing_dev" 2>/dev/null | grep -qx 'crypto_LUKS'; then
          if [ ! -b "/dev/mapper/$backing_name" ]; then
            n3_log "unlocking LUKS2 volume $backing_dev -> /dev/mapper/$backing_name"
            if [ -n "$backing_keyfile" ] && [ -r "$backing_keyfile" ]; then
              cryptsetup open --type luks2 --key-file "$backing_keyfile" "$backing_dev" "$backing_name"
            else
              ok=0
              for try in 1 2 3; do
                if cryptsetup open --type luks2 "$backing_dev" "$backing_name"; then
                  ok=1
                  break
                fi
                n3_log "passphrase rejected (attempt $try/3)"
              done
              if [ "$ok" -ne 1 ]; then
                n3_log "ERROR: failed to unlock $backing_dev"
                exit 1
              fi
            fi
          fi
          backing_fs="/dev/mapper/$backing_name"
        else
          n3_log "WARNING: $backing_dev is not crypto_LUKS; attempting direct ext4 mount"
          backing_fs="$backing_dev"
        fi

        mkdir -p /backing-root
        if ! mount -t ext4 -o rw,noatime "$backing_fs" /backing-root; then
          n3_log "ERROR: failed to mount backing filesystem $backing_fs"
          exit 1
        fi

        full_img="/backing-root''${img_path}"
        trace_log="/backing-root/duranium-nixos/boot-trace.log"
        mkdir -p "$(dirname "$trace_log")" 2>/dev/null || true
        {
          echo "=== duranium-n3 initrd boot trace ==="
          echo "userdata=$userdata_dev nested_loop=$nested_loop backing=$backing_dev"
          echo "img=$full_img root_label=$root_label"
        } >> "$trace_log" 2>/dev/null || true

        if [ ! -f "$full_img" ]; then
          n3_log "ERROR: missing NixOS image $full_img"
          echo "ERROR: missing $full_img" >> "$trace_log" 2>/dev/null || true
          exit 1
        fi

        root_loop="$(losetup -f --show "$full_img" 2>/dev/null || true)"
        if [ -z "$root_loop" ] || [ ! -b "$root_loop" ]; then
          n3_log "ERROR: failed to attach loop device for $full_img"
          echo "ERROR: losetup failed for $full_img" >> "$trace_log" 2>/dev/null || true
          exit 1
        fi

        found_label="$(blkid -s LABEL -o value "$root_loop" 2>/dev/null || true)"
        n3_log "attached $full_img at $root_loop (LABEL=$found_label)"
        echo "root_loop=$root_loop found_label=$found_label" >> "$trace_log" 2>/dev/null || true
        if [ "$found_label" != "$root_label" ]; then
          n3_log "ERROR: expected ext4 label '$root_label' on $root_loop, got '$found_label'"
          echo "ERROR: label mismatch expected=$root_label got=$found_label" >> "$trace_log" 2>/dev/null || true
          exit 1
        fi

        # Trigger udev so systemd sees /dev/disk/by-label/<root_label> natively.
        udevadm trigger --action=change "$root_loop" 2>/dev/null || true
        udevadm settle --timeout=10 2>/dev/null || true
        if [ ! -e "/dev/disk/by-label/$root_label" ]; then
          mkdir -p /dev/disk/by-label
          ln -sf "$root_loop" "/dev/disk/by-label/$root_label"
        fi
      '';
    };

    # Keep the backing mount accessible after switch_root so boot-trace.log,
    # future image expansion, and Phase 2 migration stay inspectable.
    boot.initrd.systemd.services.duranium-ufs-backing-move = {
      description = "Move unlocked backing FS mount into /sysroot/run/duranium-backing";
      unitConfig = {
        DefaultDependencies = false;
        ConditionPathIsMountPoint = "/backing-root";
      };
      after = [ "sysroot.mount" "duranium-ufs-root-setup.service" ];
      before = [ "initrd-root-fs.target" "initrd-switch-root.target" ];
      wantedBy = [ "initrd-switch-root.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        mkdir -p /sysroot/run/duranium-backing
        mount --move /backing-root /sysroot/run/duranium-backing 2>/dev/null || true
      '';
    };

    # Consume optional operator-staged SSH public key (never private keys,
    # never baked into Nix store) into the admin user's ~/.ssh/authorized_keys.
    systemd.services.duranium-provision-admin-key = {
      description = "Install operator-staged SSH public key for Duranium admin user";
      wantedBy = [ "multi-user.target" ];
      after = [ "local-fs.target" "systemd-tmpfiles-setup.service" ];
      before = [ "sshd.service" ];
      unitConfig.ConditionPathExists = "/var/lib/duranium/admin_authorized_keys";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        admin="${config.duranium.admin.user}"
        src="/var/lib/duranium/admin_authorized_keys"
        home_dir="$(getent passwd "$admin" | cut -d: -f6)"
        if [ -n "$home_dir" ] && [ -s "$src" ]; then
          install -d -m 0700 -o "$admin" -g users "$home_dir/.ssh"
          touch "$home_dir/.ssh/authorized_keys"
          while IFS= read -r keyline; do
            [ -n "$keyline" ] || continue
            grep -qxF "$keyline" "$home_dir/.ssh/authorized_keys" || printf '%s\n' "$keyline" >> "$home_dir/.ssh/authorized_keys"
          done < "$src"
          chown "$admin":users "$home_dir/.ssh/authorized_keys"
          chmod 0600 "$home_dir/.ssh/authorized_keys"
          rm -f "$src"
        fi
      '';
    };

    # Also allow rootfs image to coexist with Alpine recovery utilities.
    environment.systemPackages = with pkgs; [
      cryptsetup
      util-linux
      (pkgs.writeShellScriptBin "duranium-n3-status" ''
        set -eu
        echo "=== Duranium N3 Internal UFS Status ==="
        uname -a
        echo "--- Root mount ---"
        findmnt /
        echo "--- Backing mount ---"
        findmnt /run/duranium-backing || echo "(not moved to /run/duranium-backing)"
        echo "--- Loop devices ---"
        losetup -a
        echo "--- Device-mapper ---"
        ls -la /dev/mapper/
        echo "--- Nix DB registration ---"
        ls -la /var/lib/duranium/nix-db-registered /nix-path-registration 2>&1 || true
        echo "--- Root ownership check ---"
        stat -c '%U:%G %a %n' / /tmp /nix /nix/store /etc
      '')
    ];
    })
  ];
}
