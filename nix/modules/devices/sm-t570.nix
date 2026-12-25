{ lib, ... }:

{
  # Future SM-T570 (Wi-Fi) specialization kept aligned with SM-T575 through
  # gtactive3-common.nix and soc/exynos9810.nix.
  # Not built or hardware-tested in the N0/N1 SM-T575 milestone.
  imports = [
    ./gtactive3-common.nix
  ];

  duranium.deviceInfo = {
    name = "Samsung Galaxy Tab Active3 (Wi-Fi)";
    codename = "samsung-gtactive3wifi";
    models = [ "SM-T570" ];
    dtb = "exynos/exynos9810-gtactive3wifi";
  };

  networking.hostName = lib.mkDefault "duranium-t570";

  duranium.boot = {
    rootLabel = lib.mkDefault "nixos-t570";
    entryName = lib.mkDefault "duranium-nixos-t570";
    entryTitle = lib.mkDefault "Duranium NixOS (SM-T570 Experimental)";
    dtbVariant = lib.mkDefault "gtactive3wifi";
  };

  networking.modemmanager.enable = lib.mkForce false;
}
