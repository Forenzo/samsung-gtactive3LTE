{ config, lib, pkgs, ... }:

let
  cfg = config.duranium.power;

  batteryCareTool = pkgs.writeShellScriptBin "duranium-battery-care" ''
    set -eu
    PS="/sys/class/power_supply/max170xx_battery"
    if [ ! -d "$PS" ]; then
      echo "max170xx_battery sysfs not found" >&2
      exit 1
    fi
    cmd="''${1:-status}"
    case "$cmd" in
      status)
        for f in status capacity voltage_now current_now temp health charge_control_end_threshold; do
          [ -r "$PS/$f" ] && printf '%s=%s\n' "$f" "$(cat "$PS/$f")"
        done
        ;;
      limit)
        pct="''${2:?Usage: duranium-battery-care limit <60..100>}"
        if [ ! -w "$PS/charge_control_end_threshold" ]; then
          echo "Run as root to write $PS/charge_control_end_threshold" >&2
          exit 1
        fi
        printf '%s\n' "$pct" > "$PS/charge_control_end_threshold"
        echo "charge_control_end_threshold set to $(cat "$PS/charge_control_end_threshold")%"
        ;;
      *)
        echo "Usage: duranium-battery-care [status|limit <60..100>]" >&2
        exit 2
        ;;
    esac
  '';

  powerStatusTool = pkgs.writeShellScriptBin "duranium-power-status" ''
    set -eu
    echo "=== DURANIUM POWER & THERMAL STATUS ==="
    if command -v tuned-adm >/dev/null 2>&1; then
      echo "TuneD: $(tuned-adm active 2>/dev/null || echo unavailable)"
    fi
    echo "--- CPU policies ---"
    for p in /sys/devices/system/cpu/cpufreq/policy*; do
      [ -d "$p" ] || continue
      printf '%s: gov=%s cur=%s min=%s max=%s\n' \
        "$(basename "$p")" \
        "$(cat "$p/scaling_governor" 2>/dev/null || echo ?)" \
        "$(cat "$p/scaling_cur_freq" 2>/dev/null || echo ?)" \
        "$(cat "$p/scaling_min_freq" 2>/dev/null || echo ?)" \
        "$(cat "$p/scaling_max_freq" 2>/dev/null || echo ?)"
    done
    echo "--- GPU devfreq ---"
    for d in /sys/class/devfreq/*; do
      [ -d "$d" ] || continue
      printf '%s: gov=%s cur=%s\n' \
        "$(basename "$d")" \
        "$(cat "$d/governor" 2>/dev/null || echo ?)" \
        "$(cat "$d/cur_freq" 2>/dev/null || echo ?)"
    done
    echo "--- Battery ---"
    duranium-battery-care status || true
    echo "--- Thermal zones ---"
    for z in /sys/class/thermal/thermal_zone*; do
      [ -d "$z" ] || continue
      printf '%s (%s): %s\n' \
        "$(basename "$z")" \
        "$(cat "$z/type" 2>/dev/null || echo ?)" \
        "$(cat "$z/temp" 2>/dev/null || echo ?)"
    done
  '';
in
{
  options.duranium.power = {
    enable = lib.mkEnableOption "Duranium power management (TuneD, UPower, battery care; no conflicting daemons)";

    defaultTunedProfile = lib.mkOption {
      type = lib.types.str;
      default = "balanced";
      description = "Default TuneD profile (preserves r39/r40 profile model without overlapping TLP/auto-cpufreq).";
    };
  };

  config = lib.mkIf cfg.enable {
    # Single power daemon: TuneD + UPower (never enable TLP or auto-cpufreq alongside).
    services.tuned = {
      enable = true;
      ppdSupport = lib.mkDefault true;
      settings.dynamic_tuning = lib.mkDefault false;
    };
    services.tlp.enable = lib.mkForce false;
    services.power-profiles-daemon.enable = lib.mkForce false;

    # Coalesce background systemd timers to reduce idle wakeups.
    systemd.settings.Manager = {
      DefaultTimerAccuracySec = "1m";
    };

    environment.systemPackages = [
      batteryCareTool
      powerStatusTool
    ];
  };
}
