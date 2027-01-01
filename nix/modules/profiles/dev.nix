{ config, lib, pkgs, ... }:

let
  cfg = config.duranium.dev;

  duraniumDevHelper = pkgs.writeShellScriptBin "duranium-dev" ''
    set -eu
    cmd="''${1:-help}"
    case "$cmd" in
      mem-check)
        avail_kb=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
        avail_mb=$((avail_kb / 1024))
        echo "MemAvailable: ''${avail_mb} MiB"
        if [ "$avail_mb" -lt 1024 ]; then
          echo "WARN: Low RAM (<1024 MiB) for local C++/Rust compilation; use remote builder or close browser tabs." >&2
          exit 1
        fi
        echo "OK: sufficient RAM for conservative local build (max-jobs=${toString cfg.maxJobs}, cores=${toString cfg.cores})."
        ;;
      check-kernel)
        repo="''${2:-.}"
        echo "N1 kernel:     $(nix eval --raw "$repo#packages.aarch64-linux.kernel-exynos9810.drvPath")"
        echo "HW-Exp kernel: $(nix eval --raw "$repo#packages.aarch64-linux.kernel-exynos9810-hw-exp.drvPath")"
        ;;
      test)
        target="''${2:-.#sm-t575-n2}"
        exec sudo nixos-rebuild test --flake "$target"
        ;;
      switch)
        target="''${2:-.#sm-t575-n2}"
        mountpoint -q /boot || sudo mount /boot
        exec sudo nixos-rebuild switch --flake "$target"
        ;;
      rollback)
        exec sudo nixos-rebuild switch --rollback
        ;;
      *)
        echo "Usage: duranium-dev [mem-check|check-kernel <repo>|test <flake>|switch <flake>|rollback]"
        ;;
    esac
  '';
in
{
  options.duranium.dev = {
    enable = lib.mkEnableOption "optional on-device development profile (tuned for Exynos 9810, 4 GB RAM, 256 GB microSD)";

    includeRust = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Install Rust toolchain (rustc, cargo, rustfmt, clippy). Kept optional
        to minimize baseline storage and memory usage on the 4 GB RAM tablet.
      '';
    };

    includeSccache = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Optionally install sccache for Rust/C++ build caching.";
    };

    maxJobs = lib.mkOption {
      type = lib.types.int;
      default = 1;
      description = "Conservative Nix max-jobs for 4 GB RAM (avoid OOM during C/C++/Rust builds).";
    };

    cores = lib.mkOption {
      type = lib.types.int;
      default = 2;
      description = "Conservative per-build core count for thermal and RAM headroom on Exynos 9810.";
    };

    remoteBuilders = lib.mkOption {
      type = lib.types.listOf (lib.types.attrsOf lib.types.anything);
      default = [ ];
      example = [
        {
          hostName = "builder.example.invalid";
          system = "aarch64-linux";
          protocol = "ssh-ng";
          sshUser = "nix-builder";
          maxJobs = 4;
          speedFactor = 4;
          supportedFeatures = [ "nixos-test" "benchmark" "big-parallel" "kvm" ];
        }
      ];
      description = ''
        Optional remote Nix build machines over SSH (nix.buildMachines).
        Never commit private SSH keys or LAN IP literals here.
      '';
    };

    zramMemoryPercent = lib.mkOption {
      type = lib.types.int;
      default = 50;
      description = "ZRAM size as percentage of 4 GB RAM (default 50% ~= 2 GiB lzo-rle).";
    };

    gcOlderThan = lib.mkOption {
      type = lib.types.str;
      default = "14d";
      description = "Retention window for automatic weekly Nix store garbage collection.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Conservative local concurrency + retain build outputs/derivations for
    # incremental on-device development without repeated rebuilds.
    nix.settings = {
      max-jobs = lib.mkDefault cfg.maxJobs;
      cores = lib.mkDefault cfg.cores;
      keep-outputs = lib.mkDefault true;
      keep-derivations = lib.mkDefault true;
    };

    nix.distributedBuilds = cfg.remoteBuilders != [ ];
    nix.buildMachines = cfg.remoteBuilders;

    # Automatic weekly GC keeping recent generations for rollback on 256 GB microSD.
    nix.gc = {
      automatic = lib.mkDefault true;
      dates = lib.mkDefault "weekly";
      options = lib.mkDefault "--delete-older-than ${cfg.gcOlderThan}";
    };

    zramSwap.memoryPercent = lib.mkDefault cfg.zramMemoryPercent;

    environment.systemPackages = with pkgs; [
      # VCS & editors / shells
      git
      neovim
      vim
      nano
      tmux
      ripgrep
      jq

      # C/C++ build toolchain & generators
      gcc
      clang
      ccache
      gnumake
      cmake
      ninja
      pkg-config
      binutils

      # Scripting
      python3

      # Device tree, kernel module, USB, audio, and DRM diagnostics
      dtc
      kmod
      pahole
      usbutils
      alsa-utils
      libdrm
      edid-decode
      i2c-tools
      strace
      gdb
      nix-tree
      duraniumDevHelper
    ]
    ++ lib.optionals cfg.includeRust [
      rustc
      cargo
      rustfmt
      clippy
    ]
    ++ lib.optionals cfg.includeSccache [
      sccache
    ];
  };
}
