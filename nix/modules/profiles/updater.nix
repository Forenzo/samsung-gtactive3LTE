{ config, lib, pkgs, ... }:

let
  cfg = config.duranium.updater;

  duraniumUpdate = pkgs.writeShellScriptBin "duranium-update" (
    builtins.readFile ../../../scripts/duranium-update.sh
  );
in
{
  options.duranium.updater = {
    enable = lib.mkEnableOption "Duranium native NixOS generation CLI update prototype";

    channel = lib.mkOption {
      type = lib.types.enum [ "stable" "testing" "development" ];
      default = "development";
      description = ''
        Release channel policy:
        - stable: physically verified releases only (never experimental kernels)
        - testing: compiled and partially validated releases
        - development: ongoing experimental work
      '';
    };

    flakeRef = lib.mkOption {
      type = lib.types.str;
      default = "github:Forenzo/samsung-gtactive3LTE/work/duranium-nixos-n2#sm-t575-n2";
      description = "Flake reference inspected by duranium-update.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.etc."duranium/update-channel".text = "${cfg.channel}\n";
    environment.etc."duranium/update-flake-ref".text = "${cfg.flakeRef}\n";

    environment.systemPackages = [
      duraniumUpdate
    ];
  };
}
