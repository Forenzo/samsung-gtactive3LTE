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

      gtactive3UsbPrep = pkgsAarch64.callPackage ./nix/pkgs/gtactive3-usb-prep {
        inherit repoRoot;
      };

      mkDeviceSystem = deviceModule:
        nixpkgs.lib.nixosSystem {
          system = targetSystem;
          specialArgs = {
            inherit exynos9810Kernel gtactive3UsbPrep vanilla-mobile-nixos;
          };
          modules = [
            ./nix/modules/common/base.nix
            ./nix/modules/vendors/samsung.nix
            ./nix/modules/soc/exynos9810.nix
            ./nix/modules/boot/duranium-efi.nix
            deviceModule
          ];
        };

      smT575 = mkDeviceSystem ./nix/modules/devices/sm-t575.nix;
      smT570 = mkDeviceSystem ./nix/modules/devices/sm-t570.nix;

      rootfsSmT575Ext4 = pkgsAarch64.callPackage ./nix/pkgs/rootfs-image {
        nixosSystem = smT575;
        label = "nixos-t575";
        imageSizeMiB = 4096;
      };

      efiBootBundleSmT575 = pkgsAarch64.callPackage ./nix/pkgs/efi-boot-bundle {
        nixosSystem = smT575;
        entryName = "duranium-nixos-n1";
        entryTitle = "Duranium NixOS N1 (SM-T575 Experimental)";
        dtbVariant = "gtactive3";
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
        device-sm-t570 = ./nix/modules/devices/sm-t570.nix;
      };

      nixosConfigurations = {
        sm-t575 = smT575;
        # Future SM-T570 (Wi-Fi) configuration sharing common/SoC/device modules.
        sm-t570 = smT570;
      };

      packages.${targetSystem} = {
        kernel-exynos9810 = exynos9810Kernel;
        # Exposed separately as a derivation to match vanilla-mobile-nixos caching pattern.
        kernel-exynos9810-configfile = pkgsAarch64.runCommand "linux-exynos9810-configfile" { } ''
          cp "${exynos9810Kernel.configfile}" "$out"
        '';
        gtactive3-usb-prep = gtactive3UsbPrep;
        dtb-gtactive3 = pkgsAarch64.runCommand "exynos9810-gtactive3.dtb" { } ''
          cp "${exynos9810Kernel}/dtbs/exynos/exynos9810-gtactive3.dtb" "$out"
        '';
        dtb-gtactive3wifi = pkgsAarch64.runCommand "exynos9810-gtactive3wifi.dtb" { } ''
          cp "${exynos9810Kernel}/dtbs/exynos/exynos9810-gtactive3wifi.dtb" "$out"
        '';
        toplevel-sm-t575 = smT575.config.system.build.toplevel;
        initrd-sm-t575 = smT575.config.system.build.initialRamdisk;
        efi-boot-bundle-sm-t575 = efiBootBundleSmT575;
        rootfs-sm-t575-ext4 = rootfsSmT575Ext4;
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
      };
    };
}
