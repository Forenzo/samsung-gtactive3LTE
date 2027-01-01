{ config, lib, pkgs, ... }:

let
  cfg = config.duranium.desktopMode;

  startDesktopSession = pkgs.writeShellScriptBin "duranium-desktop-mode" ''
    set -eu
    echo "Duranium Desktop Mode (labwc) — manual session switcher"
    echo "To avoid running two compositors simultaneously on 4 GB RAM:"
    echo "  1. Stop Phosh:   sudo systemctl stop phosh"
    echo "  2. Start labwc:  PAN_MESA_DEBUG=noafbc exec labwc"
    echo "  3. Return to tablet mode: exit labwc && sudo systemctl start phosh"
  '';
in
{
  options.duranium.desktopMode = {
    enable = lib.mkEnableOption "optional lightweight labwc desktop mode (manual switching only; never runs simultaneously with Phosh)";
  };

  config = lib.mkIf cfg.enable {
    programs.labwc.enable = true;

    xdg.portal.extraPortals = [
      pkgs.xdg-desktop-portal-wlr
    ];

    environment.systemPackages = with pkgs; [
      labwc
      wlr-randr
      startDesktopSession
    ];
  };
}
