{ config, lib, ... }:

let
  cfg = config.duranium.storage;
in
{
  options.duranium.storage = {
    enable = lib.mkEnableOption "256 GB microSD ext4 storage and wear-reduction profile (preserves journaling and write barriers)";

    journalMaxUse = lib.mkOption {
      type = lib.types.str;
      default = "128M";
      description = "Maximum persistent systemd journal disk usage on microSD.";
    };

    gcOlderThan = lib.mkOption {
      type = lib.types.str;
      default = "14d";
      description = "Retention window for weekly Nix store GC (retains recent rollback generations).";
    };
  };

  config = lib.mkIf cfg.enable {
    # Bound journal writes on the 256 GB microSD without losing crash diagnostics.
    services.journald.settings.Journal = {
      SystemMaxUse = cfg.journalMaxUse;
      RuntimeMaxUse = "32M";
      MaxRetentionSec = "14day";
    };

    # Keep /tmp on disk (not oversized tmpfs on 4 GB RAM), cleaned periodically.
    boot.tmp = {
      useTmpfs = lib.mkDefault false;
      cleanOnBoot = lib.mkDefault true;
    };

    # Safe weekly Nix store GC + hard-link deduplication (preserves active & recent
    # rollback generations; never disables ext4 journaling or write barriers).
    nix.settings.auto-optimise-store = lib.mkDefault true;
    nix.gc = {
      automatic = lib.mkDefault true;
      dates = lib.mkDefault "weekly";
      options = lib.mkDefault "--delete-older-than ${cfg.gcOlderThan}";
    };
  };
}
