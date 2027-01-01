{ config, lib, pkgs, ... }:

let
  cfg = config.duranium.apps;

  # Duranium tablet-optimized LibreOffice launcher: applies per-app GTK3
  # Wayland scaling without altering the global Phosh session scale, and
  # keeps standard OpenDocument / OOXML compatibility intact.
  libreofficeTabletWrapper = pkgs.writeShellScriptBin "duranium-libreoffice-tablet" ''
    set -eu
    export SAL_USE_VCLPLUGIN=gtk3
    export GDK_BACKEND=wayland
    export GDK_SCALE=1
    export GDK_DPI_SCALE="''${DURANIUM_LO_DPI_SCALE:-1.25}"
    export PAN_MESA_DEBUG="''${PAN_MESA_DEBUG:-noafbc}"
    exec ${pkgs.libreoffice}/bin/libreoffice --norestore "$@"
  '';

  libreofficeTabletDesktop = pkgs.makeDesktopItem {
    name = "duranium-libreoffice-tablet";
    desktopName = "LibreOffice (Tablet Scaled)";
    comment = "Touch-scaled LibreOffice launcher for SM-T575 (per-app GTK3 Wayland scaling)";
    exec = "${libreofficeTabletWrapper}/bin/duranium-libreoffice-tablet %U";
    icon = "libreoffice-startcenter";
    categories = [ "Office" ];
    terminal = false;
  };

  flathubSetupHelper = pkgs.writeShellScriptBin "duranium-flathub-setup" ''
    set -eu
    echo "Adding Flathub remote for ARM64 Flatpak apps (user scope)..."
    flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
    echo "Configured Flatpak remotes:"
    flatpak remotes --show-details
  '';
in
{
  options.duranium.apps = {
    bundle = lib.mkOption {
      type = lib.types.enum [ "minimal" "everyday" "office" "workstation" ];
      default = "everyday";
      description = ''
        Modular application profile keeping heavy apps optional on 4 GB RAM:
        - minimal: Phosh shell + GNOME Console + wl-clipboard only
        - everyday: lightweight adaptive tablet apps + Firefox fallback
        - office: everyday + LibreOffice + tablet-scaled launcher
        - workstation: office + Nautilus + extra desktop utilities
      '';
    };

    ladybird = {
      enable = lib.mkEnableOption "optional Ladybird browser (aarch64-linux preview; experimental, not security-hardened)";
    };

    flatpak = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable Flatpak with XDG portals and Flathub setup helper.";
      };

      enableSoftwareCenter = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Optional GNOME Software graphical app center (kept off by default to save RAM).";
      };
    };

    offlineOfficeAlternatives = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Install lightweight AbiWord + Gnumeric offline fallback alongside/instead of heavy suites.";
    };
  };

  config = let
    isEveryday = builtins.elem cfg.bundle [ "everyday" "office" "workstation" ];
    isOffice = builtins.elem cfg.bundle [ "office" "workstation" ];
    isWorkstation = cfg.bundle == "workstation";
  in {
    services.flatpak.enable = cfg.flatpak.enable;

    environment.systemPackages =
      lib.optionals isEveryday (with pkgs; [
        firefox
        portfolio-filemanager
        papers
        loupe
        clapper
        gnome-text-editor
        gnome-calculator
        gnome-calendar
        gnome-contacts
        gnome-clocks
        file-roller
      ])
      ++ lib.optionals isOffice [
        pkgs.libreoffice
        libreofficeTabletWrapper
        libreofficeTabletDesktop
      ]
      ++ lib.optionals isWorkstation (with pkgs; [
        nautilus
        celluloid
      ])
      ++ lib.optionals cfg.ladybird.enable [
        pkgs.ladybird
      ]
      ++ lib.optionals cfg.offlineOfficeAlternatives (with pkgs; [
        abiword
        gnumeric
      ])
      ++ lib.optionals cfg.flatpak.enable [
        flathubSetupHelper
      ]
      ++ lib.optionals (cfg.flatpak.enable && cfg.flatpak.enableSoftwareCenter) [
        pkgs.gnome-software
      ];
  };
}
