{ config, lib, pkgs, exynos9810Kernel, gtactive3UsbPrep, ... }:

{
  options.duranium.soc.exynos9810 = {
    enable = lib.mkEnableOption "Exynos 9810 SoC support" // {
      default = true;
    };

    enableExperimentalC2 = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Keep exynos9810_c2=0 by default: C2 with all 8 cores caused hangs
        in r24 testing (see docs/STATUS.md). Only flip for isolated tests.
      '';
    };

    usbDualRole = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Enable dual-role-safe USB preparation: skips forcing MAX77705 COM_USB
        when max77705-usbc has already selected host role or when
        gtactive3wifi.usb_switch=0 is passed, loads xhci_hcd/xhci_plat_hcd,
        and installs gtactive3-usb-recovery for gadget recovery testing.
      '';
    };
  };

  config = lib.mkIf config.duranium.soc.exynos9810.enable {
    # Independent kernel package built outside userspace closures so
    # userspace-only changes reuse the cached kernel output.
    boot.kernelPackages = lib.mkForce (pkgs.linuxPackagesFor exynos9810Kernel);

    # UFS, MMC, and USB DRD PHY are compiled as modules in
    # config-postmarketos-exynos9810.aarch64; ext4/vfat/nls are built-in.
    # Include storage modules in initrd for root filesystem discovery.
    # Disable NixOS's default x86/PCI/SATA initrd module list so initrd build
    # only requests modules actually compiled in our Exynos 9810 kernel
    # (SCSI, BLK_DEV_SD, EXT4_FS, VFAT_FS, AUTOFS_FS, EFIVAR_FS, and Exynos
    # clock controllers via CONFIG_COMMON_CLK_SAMSUNG are built-in).
    boot.initrd.includeDefaultModules = false;
    boot.initrd.availableKernelModules = [
      # Internal UFS (ufs@11120000); CONFIG_PHY_SAMSUNG_UFS builds phy-exynos-ufs.ko
      "phy_exynos_ufs"
      "ufshcd_core"
      "ufshcd_pltfrm"
      "ufs_exynos"
      # microSD (mmc_2: mmc@11500000) and its S2MPS18 LDO31/LDO2 regulator stack
      "mmc_core"
      "mmc_block"
      "dw_mmc"
      "dw_mmc_pltfm"
      "dw_mmc_exynos"
      "exynos_mailbox"
      "acpm_protocol"
      "sec_core"
      "sec_acpm"
      "s2mps11"
      # USI/I2C and optional USB HID input
      "exynos_usi"
      "i2c_exynos5"
      "hid_generic"
      "usbhid"
    ];

    # Exynos 9810 SM-T575 has no TPM2 and r39 leaves CONFIG_TCG_TPM unset;
    # otherwise NixOS systemd/tpm2.nix injects missing tpm-tis / tpm-crb modules.
    boot.initrd.systemd.tpm2.enable = lib.mkDefault false;
    systemd.tpm2.enable = lib.mkDefault false;

    # Set console log level cleanly via NixOS option (avoids NixOS appending
    # a trailing loglevel=4 that overrides loglevel=7 during bring-up).
    boot.consoleLogLevel = lib.mkDefault 7;

    # Preserve verified bring-up protections from
    # pmos/aports/device/testing/device-samsung-gtactive3/kernel-cmdline.conf.
    boot.kernelParams = [
      "console=tty0"
      "fbcon=rotate:3"
      "exynos9810_cpucl1.enable=0x43"
      "clk_ignore_unused"
      "pd_ignore_unused"
      "regulator_ignore_unused"
      "watchdog.open_timeout=120"
      "oops=panic"
      "hung_task_panic=1"
      "panic=10"
      "workqueue.power_efficient=1"
      "exynos9810_csis.mc_driver_name=qcom-camss"
      (if config.duranium.soc.exynos9810.enableExperimentalC2
       then "exynos9810_c2=1"
       else "exynos9810_c2=0")
      "exynos9810_dsim_bl.power_off_level=3"
    ];

    # Match samsung-gtactive3-common/modprobe-gtactive3wifi.conf:
    # - Prevent autoload of dwc3_exynos/phy_exynos5_usbdrd before USB clock
    #   gates and the MAX77705 switch are prepared.
    # - Skip firmware-requiring wireless modules inside the initrd.
    boot.extraModprobeConfig = ''
      blacklist dwc3_exynos
      blacklist phy_exynos5_usbdrd

      install brcmfmac /bin/sh -c '[ -e /etc/initrd-release ] || exec /sbin/modprobe --ignore-install brcmfmac $CMDLINE_OPTS'
      install hci_uart /bin/sh -c '[ -e /etc/initrd-release ] || exec /sbin/modprobe --ignore-install hci_uart $CMDLINE_OPTS'
      install btbcm /bin/sh -c '[ -e /etc/initrd-release ] || exec /sbin/modprobe --ignore-install btbcm $CMDLINE_OPTS'
    '';

    # Match samsung-gtactive3-common/sysctl.conf.
    boot.kernel.sysctl = {
      "kernel.panic" = 10;
      "kernel.sched_util_clamp_min_rt_default" = 0;
    };

    # Match samsung-gtactive3-common/sleep.conf: PSCI 0.1 supports s2idle
    # (freeze) only; keep sleep disabled until wake-up is proven on SM-T575.
    systemd.sleep.settings.Sleep = {
      AllowSuspend = "no";
      AllowHibernation = "no";
      AllowSuspendThenHibernate = "no";
      AllowHybridSleep = "no";
      SuspendState = "freeze";
    };

    # Match samsung-gtactive3-common/60-gtactive3wifi-pm.rules: keep untested
    # dwc3 USB and UFS SCSI runtime PM pinned to "on".
    services.udev.extraRules = ''
      ACTION=="add|bind", SUBSYSTEM=="platform", DRIVER=="dwc3", ATTR{power/control}="on"
      ACTION=="add", SUBSYSTEM=="scsi", TEST=="power/control", ATTR{power/control}="on"
    '';

    # USB clock gate + MAX77705 data-switch preparation before dwc3/PHY load.
    systemd.services.gtactive3-usb-prep = {
      description = "Exynos 9810 USB clocks and MAX77705 data switch";
      wantedBy = [ "sysinit.target" ];
      before = [ "systemd-udev-trigger.service" ];
      after = [ "systemd-modules-load.service" ];
      unitConfig = {
        DefaultDependencies = false;
        ConditionKernelCommandLine = "!gtactive3wifi.usb_prep=0";
        ConditionPathExists = "!/run/gtactive3wifi/usb-prep.done";
      };
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        RuntimeDirectory = "gtactive3wifi";
        RuntimeDirectoryPreserve = true;
        TimeoutStartSec = 60;
        StandardOutput = "journal+console";
      };
      script =
        if config.duranium.soc.exynos9810.usbDualRole then ''
          ${gtactive3UsbPrep}/bin/gtactive3wifi-usb-prep --gates-only
          ${pkgs.kmod}/bin/modprobe -a exynos_usi i2c_exynos5 || true
          skip_switch=0
          if ${pkgs.gnugrep}/bin/grep -qw 'gtactive3wifi.usb_switch=0' /proc/cmdline; then
            skip_switch=1
          fi
          for role_file in /sys/class/usb_role/*/role; do
            if [ -r "$role_file" ] && [ "$(cat "$role_file")" = "host" ]; then
              echo "gtactive3-usb-prep: USB role is already host ($role_file); skipping COM_USB"
              skip_switch=1
            fi
          done
          if [ "$skip_switch" -eq 0 ]; then
            ${gtactive3UsbPrep}/bin/gtactive3wifi-usb-prep --switch-only || true
          fi
          ${pkgs.kmod}/bin/modprobe -a phy_exynos5_usbdrd dwc3 dwc3_exynos
          ${pkgs.kmod}/bin/modprobe -a xhci_hcd xhci_plat_hcd || true
          : > /run/gtactive3wifi/usb-prep.done
        '' else ''
          ${gtactive3UsbPrep}/bin/gtactive3wifi-usb-prep --gates-only
          ${pkgs.kmod}/bin/modprobe -a exynos_usi i2c_exynos5 || true
          ${gtactive3UsbPrep}/bin/gtactive3wifi-usb-prep --switch-only || true
          ${pkgs.kmod}/bin/modprobe -a phy_exynos5_usbdrd dwc3 dwc3_exynos
          : > /run/gtactive3wifi/usb-prep.done
        '';
    };

    # Optional manual USB gadget recovery helper (ported from
    # samsung-gtactive3-common/usb-resume-check.sh) for dual-role testing.
    environment.systemPackages = lib.mkIf config.duranium.soc.exynos9810.usbDualRole [
      (pkgs.writeShellScriptBin "gtactive3-usb-recovery" ''
        set -eu
        udc=""
        for d in /sys/class/udc/*; do
          [ -e "$d/state" ] && udc="''${d##*/}" && break
        done
        [ -n "$udc" ] || { echo "ERROR: no USB device controller found" >&2; exit 1; }
        echo "UDC: $udc state=$(cat "/sys/class/udc/$udc/state")"
        if [ "$(cat "/sys/class/udc/$udc/state")" = "configured" ]; then
          echo "PASS: gadget already configured"
          exit 0
        fi
        echo "Soft-reconnecting $udc..."
        echo disconnect > "/sys/class/udc/$udc/soft_connect"
        sleep 1
        echo connect > "/sys/class/udc/$udc/soft_connect"
        for _ in $(seq 1 15); do
          if [ "$(cat "/sys/class/udc/$udc/state")" = "configured" ]; then
            echo "PASS: gadget re-enumerated after soft reconnect"
            exit 0
          fi
          sleep 1
        done
        echo "Rebinding gadget UDC..."
        for g in /sys/kernel/config/usb_gadget/*/UDC; do
          [ "$(cat "$g" 2>/dev/null)" = "$udc" ] || continue
          echo > "$g"
          sleep 1
          echo "$udc" > "$g"
        done
        echo "Final UDC state: $(cat "/sys/class/udc/$udc/state")"
      '')
    ];

    # Work around BCM4375 PCIe D3 suspend returning -5 (system-sleep-wifi.sh).
    powerManagement.powerDownCommands = ''
      if ${pkgs.gnugrep}/bin/grep -q '^brcmfmac ' /proc/modules; then
        mkdir -p /run/gtactive3wifi
        : > /run/gtactive3wifi/brcmfmac-unloaded
        ${pkgs.kmod}/bin/modprobe -r brcmfmac_wcc brcmfmac || true
      fi
    '';
    powerManagement.resumeCommands = ''
      if [ -e /run/gtactive3wifi/brcmfmac-unloaded ]; then
        rm -f /run/gtactive3wifi/brcmfmac-unloaded
        ${pkgs.kmod}/bin/modprobe brcmfmac || true
      fi
    '';

    # Enable zram swap (zram + lzo-rle are built into the kernel).
    zramSwap = {
      enable = lib.mkDefault true;
      algorithm = lib.mkDefault "lzo-rle";
    };
  };
}
