{ config, lib, pkgs, ... }:

let
  cfg = config.duranium.hwAudit;
in
{
  # Opt-in userspace diagnostics & peripheral-support module for SM-T575.
  # NOT imported by default in the N1 baseline (nixosConfigurations.sm-t575)
  # so the baseline remains minimal and headless.
  #
  # Does NOT enable Phosh/Wayland, does NOT enable TAS2562 speaker playback,
  # does NOT deploy the unapproved E10 UCM candidate, and does NOT alter the
  # kernel derivation or device tree.
  options.duranium.hwAudit = {
    enable = lib.mkEnableOption "SM-T575 experimental hardware-enablement userspace tools";

    enablePipeWire = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Optionally enable PipeWire + WirePlumber for RT5665 headphone testing.
        Keep false for minimal headless N1 bring-up. TAS2562 speaker remains
        hardware-locked (GPM40-0 LOW) regardless of this option.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = with pkgs; [
      # USB / storage / optical / SCSI generic diagnostics
      cdrtools
      libusb1
      lsscsi
      sg3_utils
      udftools
      usbutils

      # USB serial console adapters
      picocom

      # Display EDID inspection (useful for USB DisplayLink / future DP testing)
      edid-decode

      # ALSA inspection / RT5665 headphone verification (TAS2562 stays locked)
      alsa-utils
    ];

    # Optional PipeWire/WirePlumber strictly for RT5665 headphone testing.
    # Never auto-installs the unapproved HiFi-t575-e10-candidate.conf UCM.
    services.pipewire = lib.mkIf cfg.enablePipeWire {
      enable = true;
      alsa.enable = true;
      pulse.enable = true;
      wireplumber.enable = true;
    };
  };
}
