{
  description = "Duranium NixOS (N0/N1) for Samsung Galaxy Tab Active3 (SM-T575 / Exynos 9810)";

  inputs = {
    # Pin nixpkgs to the same unstable revision validated with
    # vanilla-mobile-nixos (rev 23bf3288d87fd6d46b0f2ef6e7050b770839f5d6).
    nixpkgs.url = "https://releases.nixos.org/nixos/unstable/nixos-27.05pre1143916.23bf3288d87f/nixexprs.tar.zst";

    # Reference upstream pinned for transparent revision tracking & selective
    # module evaluation (MIT License). Do not import the full SDM845/Hyprland
    # default module unconditionally on Exynos 9810.
    vanilla-mobile-nixos = {
      url = "github:vanilla-mobile-nixos/vanilla-mobile-nixos/f44a57a3b77fa6b94b82a1e689795c10e0cb8aa1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, vanilla-mobile-nixos }:
    let
      targetSystem = "aarch64-linux";
      # Native aarch64 packages (used directly on ARM64 CI runners and on-device).
      pkgsAarch64 = import nixpkgs {
        system = targetSystem;
        config.allowUnfree = false;
      };

      # Repository root for scoped lib.fileset inputs inside independent derivations.
      repoRoot = ./.;

      # Independent kernel package built strictly from the existing APKBUILD
      # patch stack and config (userspace changes never alter this drvPath).
      exynos9810Kernel = pkgsAarch64.callPackage ./nix/pkgs/linux-exynos9810 {
        inherit repoRoot;
        kernelVariant = "t575-r39";
      };

      # Experimental grouped USB host/OTG kernel (independent of DisplayPort
      # and experimental speaker activation so incomplete code never blocks USB).
      exynos9810KernelHwExp = pkgsAarch64.callPackage ./nix/pkgs/linux-exynos9810 {
        inherit repoRoot;
        kernelVariant = "t575-hw-exp";
        releaseSuffix = "hwexp1";
        configFileOverride = ./configs/t575-nixos-hw-exp.aarch64;
        extraPatchPaths = [
          ./patches/nixos/0001-arm64-dts-exynos-add-gtactive3-otg-overlay.patch
        ];
        extraDtbs = [ "exynos9810-gtactive3-otg.dtb" ];
        enableDisplayPort = false;
        enableSpeakerExperimental = false;
      };

      # Independently selectable DisplayPort scaffold kernel (NOT used by default).
      exynos9810KernelHwExpDp = pkgsAarch64.callPackage ./nix/pkgs/linux-exynos9810 {
        inherit repoRoot;
        kernelVariant = "t575-hw-exp-dp";
        releaseSuffix = "hwexp1-dp";
        configFileOverride = ./configs/t575-nixos-hw-exp.aarch64;
        extraPatchPaths = [
          ./patches/nixos/0001-arm64-dts-exynos-add-gtactive3-otg-overlay.patch
        ];
        extraDtbs = [ "exynos9810-gtactive3-otg.dtb" ];
        enableDisplayPort = true;
        enableSpeakerExperimental = false;
      };

      # Independently selectable E10+ speaker kernel (allow_activation still defaults 0).
      exynos9810KernelHwExpSpk = pkgsAarch64.callPackage ./nix/pkgs/linux-exynos9810 {
        inherit repoRoot;
        kernelVariant = "t575-hw-exp-spk";
        releaseSuffix = "hwexp1-spk";
        configFileOverride = ./configs/t575-nixos-hw-exp.aarch64;
        extraPatchPaths = [
          ./patches/nixos/0001-arm64-dts-exynos-add-gtactive3-otg-overlay.patch
        ];
        extraDtbs = [ "exynos9810-gtactive3-otg.dtb" ];
        enableDisplayPort = false;
        enableSpeakerExperimental = true;
      };

      gtactive3UsbPrep = pkgsAarch64.callPackage ./nix/pkgs/gtactive3-usb-prep {
        inherit repoRoot;
      };

      mkDeviceSystemWithKernel = kernelPkg: deviceModule:
        nixpkgs.lib.nixosSystem {
          system = targetSystem;
          specialArgs = {
            exynos9810Kernel = kernelPkg;
            inherit gtactive3UsbPrep vanilla-mobile-nixos;
          };
          modules = [
            ./nix/modules/common/base.nix
            ./nix/modules/vendors/samsung.nix
            ./nix/modules/soc/exynos9810.nix
            ./nix/modules/boot/duranium-efi.nix
            deviceModule
          ];
        };

      smT575 = mkDeviceSystemWithKernel exynos9810Kernel ./nix/modules/devices/sm-t575.nix;
      smT570 = mkDeviceSystemWithKernel exynos9810Kernel ./nix/modules/devices/sm-t570.nix;
      smT575HwExp = mkDeviceSystemWithKernel exynos9810KernelHwExp ./nix/modules/devices/sm-t575-hw-exp.nix;
      # N2 graphical tablet configuration reuses the cached HW-Exp kernel
      # derivation (ZERO kernel rebuild for userspace/Phosh changes!).
      smT575N2 = mkDeviceSystemWithKernel exynos9810KernelHwExp ./nix/modules/devices/sm-t575-n2.nix;
      # N3 internal UFS loop-backed installation (inside existing LUKS2 loop0p6)
      # preserves the complete N2 tablet environment and reuses the exact same
      # HW-Exp kernel derivation with zero kernel rebuild.
      smT575Ufs = mkDeviceSystemWithKernel exynos9810KernelHwExp ./nix/modules/devices/sm-t575-ufs.nix;

      rootfsSmT575Ext4 = pkgsAarch64.callPackage ./nix/pkgs/rootfs-image {
        nixosSystem = smT575;
        label = "nixos-t575";
        imageSizeMiB = null;
        freePercent = 20;
        minFreeMiB = 1024;
        alignMiB = 64;
      };

      rootfsSmT575HwExpExt4 = pkgsAarch64.callPackage ./nix/pkgs/rootfs-image {
        nixosSystem = smT575HwExp;
        label = "nixos-t575-hwexp";
        imageSizeMiB = null;
        freePercent = 20;
        minFreeMiB = 1024;
        alignMiB = 64;
      };

      # Target microSD Partition 2: 80 GiB ext4 (nixos-t575-n2), expandable via resize2fs.
      rootfsSmT575N2Ext4 = pkgsAarch64.callPackage ./nix/pkgs/rootfs-image {
        nixosSystem = smT575N2;
        label = "nixos-t575-n2";
        imageSizeMiB = null;
        freePercent = 20;
        minFreeMiB = 1024;
        alignMiB = 64;
        maxImageSizeMiB = 81920;
      };

      # Target internal UFS backing FS (loop0p6 ~39.9 GiB LUKS2 ext4).
      # Cap initial auto-sized image at 32 GiB so Alpine recovery keeps headroom;
      # macOS installer expands the image on-device (default 16 GiB).
      rootfsSmT575UfsExt4 = pkgsAarch64.callPackage ./nix/pkgs/rootfs-image {
        nixosSystem = smT575Ufs;
        label = "nixos-t575-n3";
        imageSizeMiB = null;
        freePercent = 20;
        minFreeMiB = 1024;
        alignMiB = 64;
        maxImageSizeMiB = 32768;
      };

      t575NixosDiag = pkgsAarch64.writeShellScriptBin "t575-nixos-diag" (
        builtins.readFile ./scripts/t575-nixos-diag.sh
      );

      efiBootBundleSmT575 = pkgsAarch64.callPackage ./nix/pkgs/efi-boot-bundle {
        nixosSystem = smT575;
        entryName = "duranium-nixos-n1";
        entryTitle = "Duranium NixOS N1 (SM-T575 Experimental)";
        dtbVariant = "gtactive3";
      };

      efiBootBundleSmT575HwExp = pkgsAarch64.callPackage ./nix/pkgs/efi-boot-bundle {
        nixosSystem = smT575HwExp;
        entryName = "duranium-nixos-hw-exp";
        entryTitle = "Duranium NixOS HW-Exp (SM-T575 USB Host/OTG)";
        dtbVariant = "gtactive3-otg";
      };

      efiBootBundleSmT575N2 = pkgsAarch64.callPackage ./nix/pkgs/efi-boot-bundle {
        nixosSystem = smT575N2;
        entryName = "duranium-nixos-n2";
        entryTitle = "Duranium NixOS N2 (SM-T575 Phosh Tablet)";
        dtbVariant = "gtactive3-otg";
      };

      efiBootBundleSmT575Ufs = pkgsAarch64.callPackage ./nix/pkgs/efi-boot-bundle {
        nixosSystem = smT575Ufs;
        entryName = "duranium-nixos-n3";
        entryTitle = "Duranium NixOS N3 (SM-T575 Internal UFS)";
        dtbVariant = "gtactive3-otg";
      };
    in
    {
      nixosModules = {
        duranium-base = ./nix/modules/common/base.nix;
        vendor-samsung = ./nix/modules/vendors/samsung.nix;
        soc-exynos9810 = ./nix/modules/soc/exynos9810.nix;
        boot-duranium-efi = ./nix/modules/boot/duranium-efi.nix;
        device-gtactive3-common = ./nix/modules/devices/gtactive3-common.nix;
        device-sm-t575 = ./nix/modules/devices/sm-t575.nix;
        device-sm-t575-hw-exp = ./nix/modules/devices/sm-t575-hw-exp.nix;
        device-sm-t575-n2 = ./nix/modules/devices/sm-t575-n2.nix;
        device-sm-t575-ufs = ./nix/modules/devices/sm-t575-ufs.nix;
        device-sm-t570 = ./nix/modules/devices/sm-t570.nix;
        audio-t575 = ./nix/modules/audio/t575-audio.nix;
        desktop-phosh = ./nix/modules/desktop/phosh.nix;
        desktop-mode-labwc = ./nix/modules/desktop/desktop-mode.nix;
        profile-apps = ./nix/modules/profiles/apps.nix;
        profile-dev = ./nix/modules/profiles/dev.nix;
        profile-memory-care = ./nix/modules/profiles/memory-care.nix;
        profile-power = ./nix/modules/profiles/power.nix;
        profile-storage = ./nix/modules/profiles/storage.nix;
        profile-updater = ./nix/modules/profiles/updater.nix;
      };

      nixosConfigurations = {
        sm-t575 = smT575;
        sm-t575-hw-exp = smT575HwExp;
        sm-t575-n2 = smT575N2;
        sm-t575-ufs = smT575Ufs;
        # Future SM-T570 (Wi-Fi) configuration sharing common/SoC/device modules.
        sm-t570 = smT570;
      };

      packages.${targetSystem} = {
        kernel-exynos9810 = exynos9810Kernel;
        kernel-exynos9810-hw-exp = exynos9810KernelHwExp;
        kernel-exynos9810-hw-exp-dp = exynos9810KernelHwExpDp;
        kernel-exynos9810-hw-exp-spk = exynos9810KernelHwExpSpk;
        # Exposed separately as a derivation to match vanilla-mobile-nixos caching pattern.
        kernel-exynos9810-configfile = pkgsAarch64.runCommand "linux-exynos9810-configfile" { } ''
          cp "${exynos9810Kernel.configfile}" "$out"
        '';
        gtactive3-usb-prep = gtactive3UsbPrep;
        t575-nixos-diag = t575NixosDiag;
        # Independently buildable/cacheable Ladybird browser preview (never triggers kernel rebuild).
        ladybird = pkgsAarch64.ladybird;
        dtb-gtactive3 = pkgsAarch64.runCommand "exynos9810-gtactive3.dtb" { } ''
          cp "${exynos9810Kernel}/dtbs/exynos/exynos9810-gtactive3.dtb" "$out"
        '';
        dtb-gtactive3-otg = pkgsAarch64.runCommand "exynos9810-gtactive3-otg.dtb" { } ''
          cp "${exynos9810KernelHwExp}/dtbs/exynos/exynos9810-gtactive3-otg.dtb" "$out"
        '';
        dtb-gtactive3wifi = pkgsAarch64.runCommand "exynos9810-gtactive3wifi.dtb" { } ''
          cp "${exynos9810Kernel}/dtbs/exynos/exynos9810-gtactive3wifi.dtb" "$out"
        '';
        toplevel-sm-t575 = smT575.config.system.build.toplevel;
        initrd-sm-t575 = smT575.config.system.build.initialRamdisk;
        efi-boot-bundle-sm-t575 = efiBootBundleSmT575;
        rootfs-sm-t575-ext4 = rootfsSmT575Ext4;
        toplevel-sm-t575-hw-exp = smT575HwExp.config.system.build.toplevel;
        initrd-sm-t575-hw-exp = smT575HwExp.config.system.build.initialRamdisk;
        efi-boot-bundle-sm-t575-hw-exp = efiBootBundleSmT575HwExp;
        rootfs-sm-t575-hw-exp-ext4 = rootfsSmT575HwExpExt4;
        toplevel-sm-t575-n2 = smT575N2.config.system.build.toplevel;
        initrd-sm-t575-n2 = smT575N2.config.system.build.initialRamdisk;
        efi-boot-bundle-sm-t575-n2 = efiBootBundleSmT575N2;
        rootfs-sm-t575-n2-ext4 = rootfsSmT575N2Ext4;
        toplevel-sm-t575-ufs = smT575Ufs.config.system.build.toplevel;
        initrd-sm-t575-ufs = smT575Ufs.config.system.build.initialRamdisk;
        efi-boot-bundle-sm-t575-ufs = efiBootBundleSmT575Ufs;
        rootfs-sm-t575-ufs-ext4 = rootfsSmT575UfsExt4;
      };

      # Lightweight pure-evaluation checks (no full ARM64 build required).
      checks.${targetSystem} = {
        eval-sm-t575-kernel-matches =
          assert builtins.isPath exynos9810Kernel.configfile;
          assert exynos9810Kernel.config.isYes "MODULES";
          assert builtins.elem "modules" exynos9810Kernel.outputs;
          assert builtins.elem "modules_install" exynos9810Kernel.installTargets;
          assert nixpkgs.lib.any (f: nixpkgs.lib.hasPrefix "INSTALL_MOD_PATH=" f) exynos9810Kernel.installFlags;
          assert exynos9810Kernel.version == exynos9810Kernel.modDirVersion;
          pkgsAarch64.runCommand "check-t575-eval" { } ''
            test "${smT575.config.boot.kernelPackages.kernel.modDirVersion}" = "${exynos9810Kernel.modDirVersion}"
            test "${smT575.config.hardware.deviceTree.name}" = "exynos/exynos9810-gtactive3.dtb"
            test "${smT575.config.fileSystems."/".fsType}" = "ext4"
            test "${smT575.config.fileSystems."/".device}" = "/dev/disk/by-label/nixos-t575"
            touch "$out"
          '';
        eval-sm-t575-hw-exp =
          assert builtins.isPath exynos9810KernelHwExp.configfile;
          assert exynos9810KernelHwExp.config.isYes "MODULES";
          assert exynos9810KernelHwExp.config.isYes "USB_DWC3_DUAL_ROLE";
          assert exynos9810KernelHwExp.config.isModule "USB_XHCI_HCD";
          assert exynos9810KernelHwExp.config.isModule "USB_XHCI_PLATFORM";
          assert builtins.elem "modules" exynos9810KernelHwExp.outputs;
          assert exynos9810KernelHwExp.version == exynos9810KernelHwExp.modDirVersion;
          assert smT575HwExp.config.duranium.soc.exynos9810.usbDualRole;
          assert !smT575HwExp.config.duranium.audio.enableExperimentalSpeaker;
          pkgsAarch64.runCommand "check-t575-hw-exp-eval" { } ''
            test "${smT575HwExp.config.hardware.deviceTree.name}" = "exynos/exynos9810-gtactive3-otg.dtb"
            test "${smT575HwExp.config.duranium.boot.entryName}" = "duranium-nixos-hw-exp"
            touch "$out"
          '';
        eval-sm-t575-n2 =
          assert smT575N2.config.services.desktopManager.phosh.enable;
          assert smT575N2.config.systemd.services.phosh.environment.PAN_MESA_DEBUG == "noafbc";
          assert smT575N2.config.duranium.memoryCare.enable;
          assert smT575N2.config.services.earlyoom.enable;
          assert !smT575N2.config.systemd.oomd.enable;
          assert !smT575N2.config.duranium.audio.enableExperimentalSpeaker;
          assert smT575N2.config.boot.kernelPackages.kernel.drvPath == exynos9810KernelHwExp.drvPath;
          pkgsAarch64.runCommand "check-t575-n2-eval" { } ''
            test "${smT575N2.config.hardware.deviceTree.name}" = "exynos/exynos9810-gtactive3-otg.dtb"
            test "${smT575N2.config.duranium.boot.entryName}" = "duranium-nixos-n2"
            test "${smT575N2.config.fileSystems."/".device}" = "/dev/disk/by-label/nixos-t575-n2"
            touch "$out"
          '';
        eval-sm-t575-ufs =
          assert smT575Ufs.config.duranium.ufsBoot.enable;
          assert !smT575Ufs.config.boot.loader.systemd-boot.enable;
          assert smT575Ufs.config.services.desktopManager.phosh.enable;
          assert smT575Ufs.config.duranium.apps.bundle == "office";
          assert smT575Ufs.config.duranium.apps.ladybird.enable;
          assert smT575Ufs.config.boot.kernelPackages.kernel.drvPath == exynos9810KernelHwExp.drvPath;
          assert exynos9810KernelHwExp.config.isYes "BLK_DEV_LOOP";
          assert exynos9810KernelHwExp.config.isYes "BLK_DEV_DM";
          assert exynos9810KernelHwExp.config.isYes "DM_CRYPT";
          assert exynos9810KernelHwExp.config.isYes "EXT4_FS";
          pkgsAarch64.runCommand "check-t575-ufs-eval" { } ''
            test "${smT575Ufs.config.hardware.deviceTree.name}" = "exynos/exynos9810-gtactive3-otg.dtb"
            test "${smT575Ufs.config.duranium.boot.entryName}" = "duranium-nixos-n3"
            test "${smT575Ufs.config.fileSystems."/".device}" = "/dev/disk/by-label/nixos-t575-n3"
            touch "$out"
          '';
      };
    };
}
