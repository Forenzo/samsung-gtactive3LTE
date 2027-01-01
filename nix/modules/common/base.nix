{ config, lib, pkgs, ... }:

let
  cfg = config.duranium;
in
{
  options.duranium = {
    admin = {
      user = lib.mkOption {
        type = lib.types.str;
        default = "duranium";
        description = "Primary administrative user for N0/N1 SSH bring-up.";
      };

      authorizedKeys = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = ''
          SSH public keys authorized for the admin user. Supply via an
          out-of-tree override or deployment module; never commit private keys.
        '';
      };
    };

    # N1 keeps Phosh disabled by default; N2 graphical configurations set
    # duranium.phosh.allowGraphical = true explicitly.
    phosh = {
      enable = lib.mkEnableOption "Phosh mobile desktop (N2 milestone)";
      allowGraphical = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Explicit opt-in unlocking graphical Phosh sessions (remains false in headless N1/HWEXP).";
      };
    };
  };

  config = {
    assertions = [
      {
        assertion = !cfg.phosh.enable || cfg.phosh.allowGraphical;
        message = "duranium.phosh.enable requires duranium.phosh.allowGraphical = true (use sm-t575-n2 for graphical builds).";
      }
    ];

    # Conventional NixOS with systemd PID 1 and flakes enabled.
    nix.settings = {
      experimental-features = [ "nix-command" "flakes" ];
      auto-optimise-store = true;
      trusted-users = [ "root" "@wheel" ];
      # Always retain the official NixOS binary cache; custom caches are
      # configured separately (see docs/nixos/CACHING.md).
      substituters = lib.mkBefore [ "https://cache.nixos.org" ];
    };

    # Explicit headless N0/N1 baseline: no display server or desktop yet.
    services.xserver.enable = false;

    # Networking & key-only SSH.
    networking.networkmanager.enable = lib.mkDefault true;
    services.openssh = {
      enable = true;
      settings = {
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PermitRootLogin = "no";
      };
    };

    # Persistent user storage & basic terminal environment.
    users.mutableUsers = true;
    users.users.${cfg.admin.user} = {
      isNormalUser = true;
      extraGroups = [ "wheel" "networkmanager" "video" "audio" "input" "i2c" ];
      openssh.authorizedKeys.keys = cfg.admin.authorizedKeys;
    };

    security.sudo.wheelNeedsPassword = true;

    # Minimal hardware diagnostic & NixOS reconfiguration tooling.
    environment.systemPackages = with pkgs; [
      # Terminal / admin basics
      coreutils
      curl
      diffutils
      findutils
      git
      gnugrep
      gnused
      htop
      jq
      less
      lsof
      nano
      ripgrep
      tmux
      vim

      # Networking diagnostics
      ethtool
      iproute2
      iw
      openssh
      tcpdump

      # Hardware / SoC bring-up diagnostics
      alsa-utils
      e2fsprogs
      evtest
      i2c-tools
      libdrm
      parted
      pciutils
      strace
      usbutils
      v4l-utils
    ];

    # Keep persistent state directory for external runtime firmware imports
    # (proprietary Samsung/Broadcom blobs are never committed to Git).
    systemd.tmpfiles.rules = [
      "d /var/lib/firmware 0755 root root -"
      "d /var/lib/duranium 0755 root root -"
    ];

    # UPower baseline adapted from vanilla-mobile-nixos power-management.nix
    # (MIT, rev f44a57a3b77fa6b94b82a1e689795c10e0cb8aa1).
    # TLP is intentionally NOT enabled here to avoid conflicting with
    # SoC-specific power rules and future TuneD profiles.
    services.upower = {
      enable = lib.mkDefault true;
      percentageLow = lib.mkDefault 15;
      percentageCritical = lib.mkDefault 5;
      percentageAction = lib.mkDefault 3;
      criticalPowerAction = lib.mkDefault "PowerOff";
    };

    # Conventional NixOS stateVersion pinned to the initial migration branch.
    system.stateVersion = lib.mkDefault "25.05";
  };
}
