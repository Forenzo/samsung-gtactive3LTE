{ config, lib, pkgs, ... }:

{
  imports = [
    ./sm-t575.nix
    ./sm-t575-hw-audit.nix
    ../audio/t575-audio.nix
    ../desktop/phosh.nix
    ../desktop/desktop-mode.nix
    ../profiles/apps.nix
    ../profiles/dev.nix
    ../profiles/memory-care.nix
    ../profiles/power.nix
    ../profiles/storage.nix
    ../profiles/updater.nix
  ];

  # Distinct EFI entry and ext4 label so N1 (nixos-t575), HW-Exp
  # (nixos-t575-hwexp), N2 (nixos-t575-n2), r39, r35, and Android all coexist
  # safely on the 256 GB development microSD without touching internal UFS.
  duranium.boot = {
    rootLabel = lib.mkForce "nixos-t575-n2";
    entryName = lib.mkForce "duranium-nixos-n2";
    entryTitle = lib.mkForce "Duranium NixOS N2 (SM-T575 Phosh Tablet)";
    dtbVariant = lib.mkForce "gtactive3-otg";
  };

  # Dual-role-safe USB preparation + hardware audit utilities (shared with HW-Exp).
  duranium.soc.exynos9810.usbDualRole = true;
  duranium.hwAudit.enable = true;

  # N2.0 — Touch-first Phosh + Phoc + Stevia OSK + GNOME Console + Mali-G72 noafbc.
  duranium.phosh = {
    enable = true;
    allowGraphical = true;
    scale = lib.mkDefault 1.5;
    reducedMotion = lib.mkDefault true;
    osk.default = lib.mkDefault "stevia";
    clipboardHistory.enable = lib.mkDefault false;
  };

  # N2.1 — PipeWire + WirePlumber for RT5665 headphones & USB/BT audio.
  # TAS2562 speaker remains LOCKED (allow_activation=0, GPM40-0 LOW) by default.
  duranium.audio = {
    enable = true;
    enablePipeWire = lib.mkDefault true;
    enableExperimentalSpeaker = lib.mkDefault false;
  };

  # Include the requested office suite and Ladybird preview in N2 by default.
  # Labwc desktop mode remains opt-in; Firefox remains the compatibility fallback.
  duranium.apps = {
    bundle = lib.mkDefault "office";
    ladybird.enable = lib.mkDefault true;
    flatpak.enable = lib.mkDefault true;
  };

  # N2.1 / N2.2 — Memory Care, Power, 256 GB microSD Storage, CLI Updater.
  duranium.memoryCare = {
    enable = lib.mkDefault true;
    profile = lib.mkDefault "balanced";
  };
  duranium.power.enable = lib.mkDefault true;
  duranium.storage.enable = lib.mkDefault true;
  duranium.updater.enable = lib.mkDefault true;

  # Optional heavy profiles kept disabled by default.
  duranium.dev.enable = lib.mkDefault false;
  duranium.desktopMode.enable = lib.mkDefault false;

  # Include passive diag collector, benchmark harness, and Mesa diagnostics.
  environment.systemPackages = with pkgs; [
    mesa-demos
    (pkgs.writeShellScriptBin "t575-nixos-diag" (
      builtins.readFile ../../../scripts/t575-nixos-diag.sh
    ))
    (pkgs.writeShellScriptBin "t575-n2-benchmark" (
      builtins.readFile ../../../scripts/t575-n2-benchmark.sh
    ))
  ];
}
