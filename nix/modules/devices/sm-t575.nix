{ config, lib, ... }:

{
  imports = [
    ./gtactive3-common.nix
  ];

  duranium.deviceInfo = {
    name = "Samsung Galaxy Tab Active3 (LTE)";
    codename = "samsung-gtactive3";
    models = [ "SM-T575" "SM-T575N" ];
    dtb = "exynos/exynos9810-gtactive3";
  };

  networking.hostName = lib.mkDefault "duranium-t575";

  duranium.boot = {
    rootLabel = lib.mkDefault "nixos-t575";
    entryName = lib.mkDefault "duranium-nixos-n1";
    entryTitle = lib.mkDefault "Duranium NixOS N1 (SM-T575 Experimental)";
    dtbVariant = lib.mkDefault "gtactive3";
  };

  # LTE modem (Shannon CP) remains intentionally disabled for N0/N1 bring-up.
  # Note: exynos9810-gtactive3.dts keeps brcm,board-type = "samsung,gtactive3wifi"
  # for BCM4375 Wi-Fi; Bluetooth firmware is loaded from /var/lib/firmware.
  networking.modemmanager.enable = lib.mkForce false;
}
