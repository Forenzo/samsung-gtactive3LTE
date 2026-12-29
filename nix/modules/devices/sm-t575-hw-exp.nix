{ config, lib, pkgs, ... }:

{
  imports = [
    ./sm-t575.nix
    ./sm-t575-hw-audit.nix
    ../audio/t575-audio.nix
    ../profiles/dev.nix
  ];

  # Separate EFI loader entry and OTG DTB so the clean N1 baseline
  # (duranium-nixos-n1 / exynos9810-gtactive3.dtb) and r39/r35 stay untouched.
  duranium.boot = {
    rootLabel = lib.mkForce "nixos-t575-hwexp";
    entryName = lib.mkForce "duranium-nixos-hw-exp";
    entryTitle = lib.mkForce "Duranium NixOS HW-Exp (SM-T575 USB Host/OTG)";
    dtbVariant = lib.mkForce "gtactive3-otg";
  };

  # Dual-role-safe USB preparation: avoids racing COM_USB against
  # max77705-usbc role switching when an OTG peripheral is attached at boot,
  # loads xhci_hcd / xhci_plat_hcd, and installs gtactive3-usb-recovery.
  duranium.soc.exynos9810.usbDualRole = true;

  # Hardware audit userspace tools (no PipeWire auto-enable until tested).
  duranium.hwAudit.enable = true;

  # Optional on-device development toolchain (kept off by default for 4 GB RAM).
  duranium.dev.enable = lib.mkDefault false;

  # Deterministic RT5665 headphone audio stack with TAS2562 locked by default
  # (allow_activation=0, GPM40-0 LOW). Flip enableExperimentalSpeaker only for
  # supervised hardware validation on a kernel built with enableSpeakerExperimental.
  duranium.audio = {
    enable = true;
    enablePipeWire = lib.mkDefault false;
    enableExperimentalSpeaker = lib.mkDefault false;
  };

  # Read-only physical diagnostic collector (passive; no hardware writes).
  environment.systemPackages = [
    (pkgs.writeShellScriptBin "t575-nixos-diag" (
      builtins.readFile ../../../scripts/t575-nixos-diag.sh
    ))
  ];
}
