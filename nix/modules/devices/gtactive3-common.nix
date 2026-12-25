{ config, lib, pkgs, ... }:

let
  # Read the per-unit Wi-Fi MAC from EFS read-only via debugfs (never mounts
  # or writes EFS), matching samsung-gtactive3-common/wlan-efs-mac.
  wlanEfsMac = pkgs.writeShellScript "wlan-efs-mac" ''
    set -eu
    iface="$1"
    efs=/dev/disk/by-partlabel/efs
    [ -b "$efs" ] || exit 0
    mac=$(${pkgs.e2fsprogs}/bin/debugfs -R "cat /wifi/.mac.info" "$efs" 2>/dev/null |
      ${pkgs.coreutils}/bin/tr -d '\r\n\t ' | ${pkgs.coreutils}/bin/tr 'ABCDEF' 'abcdef')
    echo "$mac" | ${pkgs.gnugrep}/bin/grep -Eq '^[0-9a-f][048c](:[0-9a-f]{2}){5}$' || exit 0
    [ "$mac" != "00:00:00:00:00:00" ] || exit 0
    exec ${pkgs.iproute2}/bin/ip link set dev "$iface" address "$mac"
  '';
in
{
  duranium.deviceInfo = {
    manufacturer = "Samsung";
    soc = "exynos9810";
    imageSectorSize = 4096;
    screenWidth = 1200;
    screenHeight = 1920;
  };

  # Ensure NetworkManager uses BCM4375 802.11 power save (PM2), matching
  # samsung-gtactive3-common/nm-wifi-powersave.conf.
  networking.networkmanager.wifi.powersave = lib.mkDefault true;

  # Shared Galaxy Tab Active3 udev rules:
  # - Read-only EFS MAC extraction for BCM4375 (never mounts EFS)
  # - Battery care CHARGE_LIMIT=80,85 for max170xx_battery
  # - Proximity near level for bcm4775 sensor hub
  # Note: Hardware firmware files (brcmfmac4375b1-pcie.samsung,gtactive3wifi.*,
  # BCM.samsung,gtactive3.hcd) are proprietary and must be supplied in
  # /var/lib/firmware at runtime — never committed to Git.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="net", DRIVERS=="brcmfmac", RUN+="${wlanEfsMac} %k"
    ACTION!="remove", SUBSYSTEM=="power_supply", KERNEL=="max170xx_battery", TEST=="charge_control_end_threshold", ENV{CHARGE_LIMIT}="80,85"
    SUBSYSTEM=="iio", ATTR{name}=="bcm4775-proximity", ENV{PROXIMITY_NEAR_LEVEL}="1"
  '';
}
