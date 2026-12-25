{ lib
, stdenv
, fetchurl
, linuxManualConfig
, bc
, bison
, elfutils
, flex
, gmp
, libmpc
, mpfr
, openssl
, pahole
, perl
, python3
, zstd
, repoRoot
, kernelVariant ? "t575-r39"
, ...
}:

let
  # Exact torvalds/linux commit pinned by
  # pmos/aports/device/testing/linux-postmarketos-exynos9810/APKBUILD.
  # Verified SHA-512 from the APKBUILD checksum table (no duplication of patches).
  baseRev = "f47d223627f80cb7a1eb14c585fe6cb35de5e984";
  apkbuildDir = repoRoot + "/pmos/aports/device/testing/linux-postmarketos-exynos9810";

  # Scope the Nix source strictly to the kernel recipe files so userspace,
  # NixOS module, docs, or CI changes NEVER alter the kernel derivation hash
  # and therefore never trigger a kernel rebuild.
  kernelFiles = lib.fileset.toSource {
    root = apkbuildDir;
    fileset = lib.fileset.unions [
      (apkbuildDir + "/gtactive3lte_transport64.c")
      (apkbuildDir + "/t575_tas2562_locked.c")
      (apkbuildDir + "/t575-headphones.dtsi")
      (apkbuildDir + "/gtactive3.patch")
      (apkbuildDir + "/0156-rtc-s5m-S2MPS18-RTC-over-ACPM-Exynos-9810.patch")
      (apkbuildDir + "/t575-gpu-first-desktop.patch")
      (apkbuildDir + "/t575-rt5665-calibration-recovery.patch")
      (apkbuildDir + "/t575-s2idle-wfi.patch")
      (apkbuildDir + "/t575-power-management.patch")
      (apkbuildDir + "/t575-r36-transition.patch")
      (apkbuildDir + "/t575-r38-power.patch")
      (apkbuildDir + "/t575-r39-power.patch")
      (apkbuildDir + "/config-postmarketos-exynos9810.aarch64")
    ];
  };

  upstreamSrc = fetchurl {
    name = "linux-${baseRev}.tar.gz";
    url = "https://github.com/torvalds/linux/archive/${baseRev}.tar.gz";
    sha512 = "4cc471f94509680acb6f55e5c14babab5bf2a60edf014bcc48b55da8cb96dbd262645a82c81e9e2108d01d2eda59dae1844c797475a9691c7e43a43d53ff0917";
  };

  # Patch application order mirrors APKBUILD `source=` / `prepare()` strictly
  # with --fuzz=0 so silent misapplication fails fast.
  patchFiles = [
    "gtactive3.patch"
    "0156-rtc-s5m-S2MPS18-RTC-over-ACPM-Exynos-9810.patch"
    "t575-gpu-first-desktop.patch"
    "t575-rt5665-calibration-recovery.patch"
    "t575-s2idle-wfi.patch"
    "t575-power-management.patch"
    "t575-r36-transition.patch"
    "t575-r38-power.patch"
    "t575-r39-power.patch"
  ];

  # Extra files injected by APKBUILD prepare() — referenced directly in-repo.
  configFile = kernelFiles + "/config-postmarketos-exynos9810.aarch64";

  # Must match `include/config/kernel.release` built from torvalds/linux
  # f47d223627f80cb7a1eb14c585fe6cb35de5e984 with CONFIG_LOCALVERSION="".
  # Because the tarball is not a git checkout, Makefile produces `7.3.0`
  # (whereas a dirty/git tree produces `7.3.0+`). Keep in sync with Kbuild!
  version = "7.3.0";
  modDirVersion = "7.3.0";

  baseKernel = linuxManualConfig {
    inherit version modDirVersion;
    src = upstreamSrc;
    configfile = configFile;
    allowImportFromDerivation = false;
    # Use a deterministic release name matching the Alpine APKBUILD pkgrel
    # without invalidating the kernel store path on unrelated repo commits.
    extraMeta = {
      description = "Mainline Linux 7.3.0 kernel for Samsung Galaxy Tab Active3 (Exynos 9810, r39 baseline)";
      homepage = "https://github.com/Forenzo/samsung-gtactive3LTE";
      license = lib.licenses.gpl2Only;
      platforms = [ "aarch64-linux" ];
    };
  };

  kernel = baseKernel.overrideAttrs (old: {
    pname = "linux-exynos9810-${kernelVariant}";
    name = "linux-exynos9810-${kernelVariant}-${version}-r39";

    nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
      bc
      bison
      elfutils
      flex
      gmp
      libmpc
      mpfr
      openssl
      pahole
      perl
      python3
      zstd
    ];

    # Build uncompressed Image (required for uniLoader / systemd-boot PE header
    # inspection), modules, and Exynos 9810 device trees.
    buildFlags = (old.buildFlags or [ ]) ++ [
      "Image"
      "modules"
      "dtbs"
      "KBUILD_BUILD_VERSION=40-duranium-nixos"
    ];

    postPatch = (old.postPatch or "") + ''
      echo "Applying Exynos 9810 r39 patch stack from APKBUILD (--fuzz=0)..."
      ${lib.concatMapStringsSep "\n" (p: ''
        echo "  patch: ${p}"
        patch -p1 --fuzz=0 < "${kernelFiles}/${p}"
      '') patchFiles}

      # Mirror APKBUILD prepare(): inject LTE audio modules and headphone DTSI
      # directly from the repo without duplicating source files.
      cp "${kernelFiles}/gtactive3lte_transport64.c" sound/soc/samsung/
      cp "${kernelFiles}/t575_tas2562_locked.c" sound/soc/samsung/

      cat >> sound/soc/samsung/Makefile <<'EOF'
obj-$(CONFIG_SND_SOC_SAMSUNG_GTACTIVE3_RT5665) += snd-soc-gtactive3lte-transport64.o
snd-soc-gtactive3lte-transport64-y := gtactive3lte_transport64.o
obj-$(CONFIG_SND_SOC_SAMSUNG_GTACTIVE3_RT5665) += t575-tas2562-safeactive.o
t575-tas2562-safeactive-y := t575_tas2562_locked.o
EOF

      cp "${kernelFiles}/t575-headphones.dtsi" arch/arm64/boot/dts/exynos/
      printf '\n#include "t575-headphones.dtsi"\n' \
        >> arch/arm64/boot/dts/exynos/exynos9810-gtactive3.dts
    '';

    # Guarantee the installed kernel image is uncompressed `Image` and also
    # expose the two Active3 DTBs under $out/dtbs/exynos/.
    postInstall = (old.postInstall or "") + ''
      if [ -f arch/arm64/boot/Image ]; then
        cp arch/arm64/boot/Image "$out/Image"
      fi
      mkdir -p "$out/dtbs/exynos"
      for dtb in exynos9810-gtactive3.dtb exynos9810-gtactive3wifi.dtb; do
        if [ -f "arch/arm64/boot/dts/exynos/$dtb" ]; then
          cp "arch/arm64/boot/dts/exynos/$dtb" "$out/dtbs/exynos/$dtb"
        fi
      done
    '';

    # Avoid stripping / breaking module metadata beyond Kbuild's own settings.
    dontStrip = true;
    separateDebugInfo = false;

    passthru = (old.passthru or { }) // {
      inherit baseRev configFile kernelVariant modDirVersion patchFiles;
      # config-postmarketos-exynos9810.aarch64 enables CONFIG_EFI_STUB=y
      # (line 558), CONFIG_EFI=y, and CONFIG_EFI_GENERIC_STUB=y. Declare it
      # explicitly here so NixOS systemd-boot assertions pass without IFD.
      features = (old.passthru.features or old.features or { }) // {
        efiBootStub = true;
      };
      # Explicit uncompressed image and per-variant DTB paths for boot bundles.
      imagePath = "${kernel}/Image";
      dtbPath = variant: "${kernel}/dtbs/exynos/exynos9810-${variant}.dtb";
    };
  });
in
kernel
