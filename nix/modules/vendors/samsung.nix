{ config, lib, ... }:

{
  # Option schema modeled after vanilla-mobile-nixos
  # modules/nixos/vanilla-mobile/deviceInfo.nix
  # (MIT, rev f44a57a3b77fa6b94b82a1e689795c10e0cb8aa1), adapted for
  # conventional NixOS on Samsung U-Boot/systemd-boot devices.
  options.duranium.deviceInfo = {
    name = lib.mkOption {
      type = lib.types.str;
      example = "Samsung Galaxy Tab Active3 (LTE)";
    };

    codename = lib.mkOption {
      type = lib.types.str;
      example = "samsung-gtactive3";
    };

    manufacturer = lib.mkOption {
      type = lib.types.str;
      default = "Samsung";
    };

    soc = lib.mkOption {
      type = lib.types.str;
      example = "exynos9810";
    };

    models = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "SM-T575" "SM-T575N" ];
    };

    dtb = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "exynos/exynos9810-gtactive3";
      description = "Relative DTB name without .dtb suffix under kernel dtbs/.";
    };

    imageSectorSize = lib.mkOption {
      type = lib.types.int;
      default = 4096;
      description = "Logical sector size of the target UFS storage.";
    };

    screenWidth = lib.mkOption {
      type = lib.types.int;
      default = 1200;
    };

    screenHeight = lib.mkOption {
      type = lib.types.int;
      default = 1920;
    };

    protectedPartitions = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "efs" "sec_efs" "dtbo" "vbmeta" "persistent" "cpefs" ];
      description = "Samsung partitions that must never be modified or overwritten.";
    };
  };

  config = {
    # Samsung U-Boot EFI does not provide persistent writable EFI variables
    # (same convention as vanilla-mobile-nixos uboot.nix, MIT).
    boot.loader.efi.canTouchEfiVariables = false;

    # Keep proprietary vendor firmware outside Git and outside the Nix store,
    # loaded at runtime from /var/lib/firmware as configured in the existing
    # Alpine/Duranium baseline.
    boot.kernelParams = [ "firmware_class.path=/var/lib/firmware" ];

    # Avoid modifying Samsung S-Boot/vbmeta; single-press power key defaults
    # follow vanilla-mobile-nixos mobile conventions while keeping long-press
    # poweroff safe during bring-up.
    services.logind.settings = {
      Login.HandlePowerKey = lib.mkDefault "ignore";
      Login.HandlePowerKeyLongPress = lib.mkDefault "poweroff";
    };
  };
}
