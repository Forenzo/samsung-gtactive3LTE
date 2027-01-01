{ config, lib, pkgs, ... }:

let
  cfg = config.duranium.phosh;
  adminUser = config.duranium.admin.user;

  oskBenchHelper = pkgs.writeShellScriptBin "duranium-osk-info" ''
    set -eu
    echo "=== DURANIUM OSK & INPUT METHOD STATUS ==="
    echo "Configured default OSK: ${cfg.osk.default}"
    echo "Reduced motion / low-latency mode: ${if cfg.reducedMotion then "enabled" else "disabled"}"
    echo "Running OSK / IM processes:"
    ps -eo pid,rss,vsz,comm | grep -E 'stevia|squeekboard|maliit|ibus|phoc|phosh' | grep -v grep || true
    echo "Wayland clipboard tools:"
    command -v wl-copy wl-paste cliphist 2>/dev/null || true
    echo "Connected physical keyboards (/dev/input/by-path):"
    ls -la /dev/input/by-path/*kbd* 2>/dev/null || echo "none detected"
  '';
in
{
  options.duranium.phosh = {
    scale = lib.mkOption {
      type = lib.types.either lib.types.int lib.types.float;
      default = 1.5;
      description = ''
        Phoc output scale for the internal 1200x1920 8-inch DSI-1 panel.
        1.5 gives an 800x1280 logical workspace with comfortable touch targets.
      '';
    };

    xwayland = lib.mkOption {
      type = lib.types.enum [ "true" "false" "immediate" ];
      default = "true";
      description = "Enable on-demand XWayland in Phoc for legacy app and clipboard interop.";
    };

    reducedMotion = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Disable decorative GTK/shell animations for lower OSK popup latency and
        fewer compositor redraws on Mali-G72.
      '';
    };

    osk = {
      default = lib.mkOption {
        type = lib.types.enum [ "stevia" "squeekboard" ];
        default = "stevia";
        description = ''
          Default Wayland on-screen keyboard. Stevia (Phosh 0.59 native C/GTK
          OSK) is the default to eliminate legacy Squeekboard popup/input lag.
        '';
      };

      installBenchmarkCandidates = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Also install squeekboard and maliit-keyboard for side-by-side latency benchmarking.";
      };
    };

    terminal = {
      installFoot = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Install foot alongside the default touch-friendly GNOME Console.";
      };
    };

    clipboardHistory = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Enable optional bounded cliphist clipboard history (off by default to
          avoid retaining sensitive passwords/tokens unless opted in).
        '';
      };

      maxItems = lib.mkOption {
        type = lib.types.int;
        default = 50;
        description = "Maximum number of clipboard entries retained by cliphist.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    duranium.phosh.allowGraphical = true;

    # Native NixOS Phosh module (phosh 0.59 + phoc 0.59 + stevia 0.59 + ibus Wayland).
    services.desktopManager.phosh = {
      enable = true;
      user = adminUser;
      group = "users";
      phocConfig = {
        xwayland = cfg.xwayland;
        outputs.DSI-1 = {
          scale = cfg.scale;
        };
      };
    };

    # Hardware-accelerated Mali-G72 (Panfrost) Mesa EGL/OpenGL ES.
    hardware.graphics = {
      enable = true;
      extraPackages = with pkgs; [
        mesa
      ];
    };

    # CRITICAL Mali-G72 r0p1 (Bifrost v6, Panfrost) workaround recovered from
    # Alpine (panfrost-environment.conf + panfrost-profile.sh):
    # Bifrost v6 16x16 tiles split AFBC 32x8 superblocks, causing corrupted
    # icons/text and DATA_INVALID_FAULT GPU jobs. Must be set in phosh.service
    # AND user profile so phoc never advertises AFBC modifiers to clients.
    systemd.services.phosh = {
      environment = {
        PAN_MESA_DEBUG = "noafbc";
        WLR_RENDERER = "gles2";
        GDK_BACKEND = "wayland,x11";
        QT_QPA_PLATFORM = "wayland;xcb";
        MOZ_ENABLE_WAYLAND = "1";
      };
      # Graphical recovery safety: cap crash-loop restarts so SSH/TTY2 stay responsive,
      # and protect Phosh from being OOM-killed ahead of background apps (oomd-avoid.conf).
      unitConfig = {
        StartLimitBurst = 5;
        StartLimitIntervalSec = 60;
      };
      serviceConfig = {
        RestartSec = "3s";
        ManagedOOMPreference = "avoid";
      };
    };

    environment.sessionVariables = {
      PAN_MESA_DEBUG = "noafbc";
      MOZ_ENABLE_WAYLAND = "1";
      QT_QPA_PLATFORM = "wayland;xcb";
    };

    environment.extraInit = ''
      : "''${PAN_MESA_DEBUG:=noafbc}"
      export PAN_MESA_DEBUG
    '';

    # Guarantee SSH and tty2 stay independent of graphical startup failures.
    systemd.services.sshd.serviceConfig.ManagedOOMPreference = "avoid";
    systemd.services."getty@tty2".wantedBy = [ "multi-user.target" ];

    # Tablet hardware ergonomics: rotation/ALS sensors, Bluetooth, removable storage,
    # Polkit, keyring, and firewall security defaults.
    hardware.sensor.iio.enable = lib.mkDefault true;
    hardware.bluetooth = {
      enable = lib.mkDefault true;
      powerOnBoot = lib.mkDefault false;
    };
    services.udisks2.enable = lib.mkDefault true;
    services.gvfs.enable = lib.mkDefault true;
    security.polkit.enable = true;
    services.gnome.gnome-keyring.enable = lib.mkDefault true;
    networking.firewall.enable = lib.mkDefault true;

    # GSettings/dconf defaults for Active3 hardware keys, idle timeout, and reduced motion.
    programs.dconf = {
      enable = true;
      profiles.user.databases = [
        {
          settings = {
            "org/gnome/shell/keybindings" = {
              toggle-application-view = [ "<Super>a" "XF86HomePage" ];
              toggle-overview = [ "<Super>s" "XF86LaunchA" ];
              screenshot = [ "<Shift>Print" "XF86Launch1" ];
            };
            "org/gnome/desktop/session" = {
              idle-delay = lib.gvariant.mkUint32 180;
            };
            "org/gnome/desktop/interface" = {
              enable-animations = !cfg.reducedMotion;
            };
            "org/gnome/desktop/a11y/applications" = {
              screen-keyboard-enabled = true;
            };
            "sm/puri/phosh" = {
              enable-suspend = true;
            };
          };
        }
      ];
    };

    # Default touch-first terminal (GNOME Console), Wayland clipboard (wl-clipboard),
    # Phosh Mobile Settings, and optional OSK/terminal benchmark packages.
    environment.systemPackages = with pkgs; [
      gnome-console
      phosh-mobile-settings
      wl-clipboard
      brightnessctl
      wlr-randr
      oskBenchHelper
    ]
    ++ lib.optionals (cfg.osk.default == "squeekboard" || cfg.osk.installBenchmarkCandidates) [
      pkgs.squeekboard
    ]
    ++ lib.optionals cfg.osk.installBenchmarkCandidates [
      pkgs.maliit-keyboard
    ]
    ++ lib.optionals cfg.terminal.installFoot [
      pkgs.foot
    ]
    ++ lib.optionals cfg.clipboardHistory.enable [
      pkgs.cliphist
      (pkgs.writeShellScriptBin "duranium-clip-clear" ''
        set -eu
        cliphist wipe
        wl-copy --clear || true
        echo "Clipboard and bounded cliphist history cleared."
      '')
    ];

    # Optional bounded user clipboard history daemon (text only; skips binary/images).
    systemd.user.services.duranium-cliphist = lib.mkIf cfg.clipboardHistory.enable {
      description = "Bounded Wayland text clipboard history (cliphist)";
      wantedBy = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];
      serviceConfig = {
        ExecStart = "${pkgs.wl-clipboard}/bin/wl-paste --type text --watch ${pkgs.cliphist}/bin/cliphist -max-items ${toString cfg.clipboardHistory.maxItems} store";
        Restart = "on-failure";
        RestartSec = "3s";
      };
    };
  };
}
