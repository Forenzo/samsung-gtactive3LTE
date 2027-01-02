{ config, lib, ... }:

let
  cfg = config.duranium.boot;
in
{
  options.duranium.boot = {
    rootLabel = lib.mkOption {
      type = lib.types.str;
      default = "nixos-t575";
      description = "Filesystem label of the persistent writable ext4 NixOS root partition.";
    };

    rootDevice = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional explicit block device path overriding /dev/disk/by-label/<rootLabel>.";
    };

    efiMountPoint = lib.mkOption {
      type = lib.types.str;
      default = "/boot";
      description = "Mount point for the existing ESP used by U-Boot and systemd-boot.";
    };

    entryName = lib.mkOption {
      type = lib.types.str;
      default = "duranium-nixos-n1";
      description = "Loader entry filename stem (without .conf) kept separate from Alpine/r39 and r35 entries.";
    };

    entryTitle = lib.mkOption {
      type = lib.types.str;
      default = "Duranium NixOS N1 (SM-T575 Experimental)";
    };

    dtbVariant = lib.mkOption {
      type = lib.types.str;
      default = "gtactive3";
    };

    configurationLimit = lib.mkOption {
      type = lib.types.int;
      default = 5;
      description = "Number of NixOS generations kept in systemd-boot for rollback.";
    };
  };

  config = {
    # Preserve the existing boot chain:
    #   Samsung S-Boot -> uniLoader -> U-Boot -> systemd-boot -> Linux
    # Never write EFI variables (U-Boot EFI) and never overwrite existing
    # Alpine/r39 or r35 loader entries.
    boot.loader = {
      efi = {
        canTouchEfiVariables = false;
        efiSysMountPoint = cfg.efiMountPoint;
      };
      grub.enable = lib.mkDefault false;
      systemd-boot = {
        enable = lib.mkDefault true;
        editor = lib.mkDefault false;
        configurationLimit = lib.mkDefault cfg.configurationLimit;
      };
    };

    # Persistent, independently replaceable writable ext4 root filesystem.
    # Discovery defaults to filesystem label so we never hardcode partition
    # numbers or auto-format Android partitions.
    fileSystems."/" = {
      device = if cfg.rootDevice != null
               then cfg.rootDevice
               else "/dev/disk/by-label/${cfg.rootLabel}";
      fsType = "ext4";
      options = [ "rw" "noatime" ];
    };

    # Optional /boot mount is marked noauto,nofail during N1 bring-up so the
    # experimental NixOS root can boot even when the ESP is left read-only or
    # managed externally during initial testing.
    fileSystems.${cfg.efiMountPoint} = {
      device = "/dev/disk/by-partlabel/esp";
      fsType = "vfat";
      options = [ "fmask=0077" "dmask=0077" "noauto" "nofail" ];
    };

    # Pass explicit devicetree configuration to NixOS hardware handling.
    hardware.deviceTree = {
      enable = true;
      name = "exynos/exynos9810-${cfg.dtbVariant}.dtb";
    };

    # Register initial /nix/store paths on first boot from the offline ext4
    # image (mirrors NixOS sd-image convention) so nixos-rebuild works cleanly.
    systemd.services.duranium-nix-register = {
      description = "Register initial Nix store paths from /nix-path-registration";
      wantedBy = [ "multi-user.target" ];
      after = [ "local-fs.target" ];
      before = [ "nix-daemon.service" "nix-daemon.socket" ];
      unitConfig.ConditionPathExists = "/nix-path-registration";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        if [ -f /nix-path-registration ]; then
          /run/current-system/sw/bin/nix-store --load-db < /nix-path-registration
          mkdir -p /var/lib/duranium
          touch /var/lib/duranium/nix-db-registered
          rm -f /nix-path-registration
        fi
      '';
    };
  };
}
