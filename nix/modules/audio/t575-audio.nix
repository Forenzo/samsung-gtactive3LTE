{ config, lib, pkgs, ... }:

let
  cfg = config.duranium.audio;

  # Reuse the repository's verified RT5665 headphone-only UCM2 files directly
  # (never auto-activates TAS2562 speaker).
  ucmDir = ../../../pmos/aports/device/testing/device-samsung-gtactive3;
  t575UcmPkg = pkgs.runCommand "t575-alsa-ucm2" { } ''
    install -Dm644 "${ucmDir}/Galaxy_Tab_Acti.conf" \
      "$out/share/alsa/ucm2/conf.d/Galaxy_Tab_Acti/Galaxy_Tab_Acti.conf"
    install -Dm644 "${ucmDir}/HiFi.conf" \
      "$out/share/alsa/ucm2/conf.d/Galaxy_Tab_Acti/HiFi.conf"
  '';

  t575AudioStatus = pkgs.writeShellScriptBin "t575-audio-status" ''
    set -eu
    echo "=== ALSA CARDS ==="
    cat /proc/asound/cards 2>/dev/null || echo "no ALSA cards registered"
    echo "=== ALSA PCM ==="
    cat /proc/asound/pcm 2>/dev/null || true
    echo "=== AUDIO MODULES ==="
    grep -E '^(snd_soc_exynos9810_abox|snd_soc_rt5665|t575_tas2562_safeactive|snd_soc_gtactive3lte_transport64) ' /proc/modules || true
    echo "=== TAS2562 LOCK STATUS ==="
    if [ -r /sys/module/t575_tas2562_safeactive/parameters/allow_activation ]; then
      printf 'allow_activation='
      cat /sys/module/t575_tas2562_safeactive/parameters/allow_activation
    else
      echo "allow_activation=unavailable (root-only or module not loaded)"
    fi
    for p in /sys/bus/i2c/devices/4-004c/state \
             /sys/bus/i2c/devices/4-004c/fault_latched \
             /sys/bus/i2c/devices/4-004c/stats; do
      if [ -r "$p" ]; then
        printf '%s=' "$(basename "$p")"
        cat "$p"
      fi
    done
    echo "=== UCM2 ==="
    ls -la /run/current-system/sw/share/alsa/ucm2/conf.d/Galaxy_Tab_Acti 2>/dev/null || true
  '';
in
{
  options.duranium.audio = {
    enable = lib.mkEnableOption "SM-T575 deterministic audio stack (RT5665 headphones + locked TAS2562)";

    enablePipeWire = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Enable PipeWire + WirePlumber with the verified RT5665 headphone-only
        UCM2 configuration. Speaker remains locked unless explicitly opted in.
      '';
    };

    enableExperimentalSpeaker = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Opt-in runtime flag allowing bounded E10+ TAS2562 speaker activation
        (allow_activation=1, hard-capped at speakerMaxSessionMs). Requires a
        kernel built with enableSpeakerExperimental = true. Default: false.
      '';
    };

    speakerMaxSessionMs = lib.mkOption {
      type = lib.types.ints.between 1 5000;
      default = 2000;
      description = ''
        Maximum duration in ms for a single opt-in E10+ TAS2562 session.
        Default 2000 ms matches the physically verified Nov 23 E10 preview
        (2.005 s active, exit 0, GPM40-0 LOW).
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # Fix boot-time ALSA card registration races: load codec, ABOX, and the
    # TAS2562 component deterministically before the machine card driver.
    # (Prior pMOS boot note: codec probed around 4s while sysext ran at 11s.)
    boot.kernelModules = [
      "snd_soc_exynos9810_abox"
      "snd_soc_rt5665"
      "t575_tas2562_safeactive"
      "snd_soc_gtactive3lte_transport64"
    ];

    boot.extraModprobeConfig = ''
      softdep snd_soc_gtactive3lte_transport64 pre: snd_soc_exynos9810_abox snd_soc_rt5665 t575_tas2562_safeactive
      options t575_tas2562_safeactive allow_activation=${if cfg.enableExperimentalSpeaker then "1 max_session_ms=${toString cfg.speakerMaxSessionMs}" else "0"}
    '';

    # Make runtime-supplied firmware under /var/lib/firmware visible to the kernel
    # without committing any proprietary blobs to Git.
    boot.kernelParams = [ "firmware_class.path=/var/lib/firmware" ];

    environment.systemPackages = [
      pkgs.alsa-utils
      t575UcmPkg
      t575AudioStatus
    ];

    # Point ALSA UCM2 lookups at the system profile's Galaxy_Tab_Acti config
    # so RT5665 headphones work immediately without systemd-sysext timing delays.
    environment.variables.ALSA_CONFIG_UCM2 = "/run/current-system/sw/share/alsa/ucm2";

    services.pipewire = lib.mkIf cfg.enablePipeWire {
      enable = true;
      alsa.enable = true;
      pulse.enable = true;
      wireplumber.enable = true;
    };
  };
}
