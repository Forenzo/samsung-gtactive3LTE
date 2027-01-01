{ config, lib, pkgs, ... }:

let
  cfg = config.duranium.memoryCare;

  # Profile presets tuned for 4 GB physical RAM on Exynos 9810.
  # Never enables conflicting OOM daemons (systemd-oomd is disabled when
  # earlyoom is active; foreground shell, SSH, audio, and OSK are protected).
  presets = {
    performance = {
      zramAlgorithm = "lz4";
      zramMemoryPercent = 25;
      swappiness = 40;
      vfsCachePressure = 75;
      pageCluster = 0;
      earlyoomMinMem = 5;
      earlyoomMinSwap = 10;
    };
    balanced = {
      zramAlgorithm = "lzo-rle";
      zramMemoryPercent = 50;
      swappiness = 90;
      vfsCachePressure = 100;
      pageCluster = 0;
      earlyoomMinMem = 7;
      earlyoomMinSwap = 15;
    };
    memory-saver = {
      zramAlgorithm = "zstd";
      zramMemoryPercent = 75;
      swappiness = 120;
      vfsCachePressure = 125;
      pageCluster = 0;
      earlyoomMinMem = 10;
      earlyoomMinSwap = 20;
    };
    extreme-memory-saver = {
      zramAlgorithm = "zstd";
      zramMemoryPercent = 100;
      swappiness = 150;
      vfsCachePressure = 150;
      pageCluster = 0;
      earlyoomMinMem = 12;
      earlyoomMinSwap = 25;
    };
  };

  p = presets.${cfg.profile};
  algo = if cfg.zramAlgorithm != null then cfg.zramAlgorithm else p.zramAlgorithm;
  zramPct = if cfg.zramMemoryPercent != null then cfg.zramMemoryPercent else p.zramMemoryPercent;

  memStatusTool = pkgs.writeShellScriptBin "duranium-mem-status" ''
    set -eu
    echo "=== DURANIUM MEMORY CARE STATUS (profile: ${cfg.profile}) ==="
    echo "--- Physical RAM & Swap ---"
    free -h
    echo "--- /proc/meminfo key metrics ---"
    grep -E '^(MemTotal|MemFree|MemAvailable|Buffers|Cached|SwapTotal|SwapFree|Shmem|Slab):' /proc/meminfo
    echo "--- ZRAM devices & compression ratio ---"
    if command -v zramctl >/dev/null 2>&1; then
      zramctl --output NAME,ALGORITHM,DISKSIZE,DATA,COMPR,TOTAL,STREAMS,MOUNTPOINT 2>/dev/null || zramctl || true
    fi
    if [ -r /sys/block/zram0/mm_stat ]; then
      read -r orig compr mem_used _ < /sys/block/zram0/mm_stat
      if [ "$compr" -gt 0 ] 2>/dev/null; then
        ratio=$(awk -v o="$orig" -v c="$compr" 'BEGIN { printf "%.2fx", o / c }')
      else
        ratio="n/a"
      fi
      echo "zram0 orig=''${orig}B compr=''${compr}B mem_used=''${mem_used}B ratio=''${ratio}"
    fi
    echo "--- PSI Memory Pressure ---"
    cat /proc/pressure/memory 2>/dev/null || echo "PSI unavailable"
    echo "--- MGLRU ---"
    cat /sys/kernel/mm/lru_gen/enabled 2>/dev/null || echo "MGLRU sysfs not exposed"
    echo "--- Top 15 consumers by PSS (or RSS fallback) ---"
    awk '
      FNR==1 { if (pid) print pss, pid, comm; pid=FILENAME; sub("/proc/","",pid); sub("/smaps_rollup","",pid); pss=0; comm="" }
      /^Pss:/ { pss=$2 }
      END { if (pid) print pss, pid, comm }
    ' /proc/[0-9]*/smaps_rollup 2>/dev/null | sort -rn | head -n 15 | while read -r kb pid _; do
      name=$(cat "/proc/$pid/comm" 2>/dev/null || echo "?")
      printf "  %8s KiB  pid=%-6s  %s\n" "$kb" "$pid" "$name"
    done || ps -eo rss,pid,comm --sort=-rss | head -n 16
  '';
in
{
  options.duranium.memoryCare = {
    enable = lib.mkEnableOption "Duranium Memory Care (ZRAM, MGLRU, PSI-aware OOM protection for 4 GB RAM)";

    profile = lib.mkOption {
      type = lib.types.enum [ "performance" "balanced" "memory-saver" "extreme-memory-saver" ];
      default = "balanced";
      description = "Active Duranium Memory Care profile.";
    };

    zramAlgorithm = lib.mkOption {
      type = lib.types.nullOr (lib.types.enum [ "lz4" "lzo-rle" "zstd" ]);
      default = null;
      description = "Optional override for ZRAM compression algorithm (null uses profile default).";
    };

    zramMemoryPercent = lib.mkOption {
      type = lib.types.nullOr (lib.types.ints.between 10 150);
      default = null;
      description = "Optional override for ZRAM capacity as percent of physical RAM.";
    };
  };

  config = lib.mkIf cfg.enable {
    zramSwap = {
      enable = true;
      algorithm = lib.mkForce algo;
      memoryPercent = lib.mkForce zramPct;
    };

    boot.kernel.sysctl = {
      "vm.swappiness" = lib.mkDefault p.swappiness;
      "vm.vfs_cache_pressure" = lib.mkDefault p.vfsCachePressure;
      "vm.page-cluster" = lib.mkDefault p.pageCluster;
      "vm.watermark_boost_factor" = lib.mkDefault 0;
    };

    # Enable MGLRU automatically if exposed by the running kernel.
    systemd.tmpfiles.rules = [
      "w /sys/kernel/mm/lru_gen/enabled - - - - y"
    ];

    # Single OOM protection policy: disable systemd-oomd so earlyoom never
    # conflicts with it, and explicitly protect shell, compositor, OSK, SSH,
    # audio, and terminal from indiscriminate termination.
    systemd.oomd.enable = lib.mkForce false;
    services.earlyoom = {
      enable = true;
      freeMemThreshold = p.earlyoomMinMem;
      freeSwapThreshold = p.earlyoomMinSwap;
      enableNotifications = false;
      extraArgs = [
        "--avoid" "^(systemd|sshd|phosh|phoc|stevia|squeekboard|pipewire|wireplumber|gnome-console|nix-daemon)$"
        "--prefer" "^(Web Content|Isolated Web Co|WebProcess|cc1plus|ld|rustc)$"
      ];
    };

    environment.systemPackages = [
      memStatusTool
    ];
  };
}
