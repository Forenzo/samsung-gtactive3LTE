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
, configFileOverride ? null
, extraPatchPaths ? [ ]
, extraDtbs ? [ ]
, enableDisplayPort ? false
, enableSpeakerExperimental ? false
, releaseSuffix ? "r39"
, ...
}:

let
  # Exact torvalds/linux commit pinned by
  # pmos/aports/device/testing/linux-postmarketos-exynos9810/APKBUILD.
  # Verified SHA-512 from the APKBUILD checksum table (no duplication of patches).
  baseRev = "f47d223627f80cb7a1eb14c585fe6cb35de5e984";
  apkbuildDir = repoRoot + "/pmos/aports/device/testing/linux-postmarketos-exynos9810";

  # Scope the Nix source strictly to the kernel patch and extra-source files so
  # userspace, NixOS module, docs, or CI changes NEVER alter the kernel
  # derivation hash and therefore never trigger a kernel rebuild.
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

  # MUST be a genuine Nix path (builtins.isPath == true), NOT a store-path
  # string derived from lib.fileset.toSource!
  # nixpkgs' pkgs/os-specific/linux/kernel/build.nix only parses configfile via
  # readConfig when (builtins.isPath configfile || allowImportFromDerivation).
  # Passing a string caused config={}, isModular=false, missing `modules`
  # output, missing INSTALL_MOD_PATH, and omitted `modules_install` (CI run
  # 51951853650). Referencing this single file path keeps kernel derivations
  # independent of unrelated repo/userspace edits.
  configFile =
    if configFileOverride != null
    then configFileOverride
    else apkbuildDir + "/config-postmarketos-exynos9810.aarch64";

  dpScaffoldPatch = repoRoot + "/patches/nixos/0002-drm-exynos9810-dp-scaffold.patch";
  speakerOptinSource = repoRoot + "/drv/audio/t575/t575_tas2562_e10_optin.c";
  speakerMakefileLine =
    if enableSpeakerExperimental
    then "t575-tas2562-safeactive-y := t575_tas2562_e10_optin.o"
    else "t575-tas2562-safeactive-y := t575_tas2562_locked.o";
  allDtbs = [ "exynos9810-gtactive3.dtb" "exynos9810-gtactive3wifi.dtb" ] ++ extraDtbs;

  # Must match `include/config/kernel.release` built from torvalds/linux
  # f47d223627f80cb7a1eb14c585fe6cb35de5e984 with CONFIG_LOCALVERSION="".
  # Because the tarball is not a git checkout, Makefile produces `7.3.0`
  # (whereas a dirty/git tree produces `7.3.0+`). Keep in sync with Kbuild!
  version = "7.3.0";
  modDirVersion = "7.3.0";

  # nixpkgs 27.05pre's kernel/build.nix unconditionally concatenates per-module
  # kmodigest `.cer` files during postInstall (assuming CONFIG_MODULE_SIG=y).
  # The r39 Exynos 9810 config intentionally leaves CONFIG_MODULE_SIG unset,
  # so Kbuild does not invoke cmd_sign and emits no `.cer` files.
  kmodigestCatLine = "sed 's/$/\\.cer/' modules.order | xargs -d'\\n' cat > modules.cer";
  kmodigestRmLine = "sed 's/$/\\.cer/' modules.order | xargs -d'\\n' rm";
  kmodigestCatReplacement = ''if [ -s modules.order ] && [ -e "$(head -n 1 modules.order).cer" ]; then sed 's/$/\.cer/' modules.order | xargs -d'\n' cat > modules.cer; else : > modules.cer; fi'';
  kmodigestRmReplacement = ''if [ -s modules.order ] && [ -e "$(head -n 1 modules.order).cer" ]; then sed 's/$/\.cer/' modules.order | xargs -d'\n' rm; fi'';

  baseKernel =
    assert builtins.isPath configFile;
    linuxManualConfig {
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

  kernel = baseKernel.overrideAttrs (old:
    let
      oldPostInstall = old.postInstall or "";
      hasCat = lib.hasInfix kmodigestCatLine oldPostInstall;
      hasRm = lib.hasInfix kmodigestRmLine oldPostInstall;
      patchedPostInstall =
        assert lib.assertMsg (hasCat && hasRm)
          "Expected kmodigest modules.cer lines not found in nixpkgs kernel/build.nix postInstall";
        builtins.replaceStrings
          [ kmodigestCatLine kmodigestRmLine ]
          [ kmodigestCatReplacement kmodigestRmReplacement ]
          oldPostInstall;
    in
    {
      pname = "linux-exynos9810-${kernelVariant}";
      name = "linux-exynos9810-${kernelVariant}-${version}-${releaseSuffix}";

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

      # With configFile parsed properly (isModular = true), nixpkgs'
      # old.buildFlags already includes target ("Image"), "scripts_gdb",
      # "modules", and "dtbs". Only append KBUILD_BUILD_VERSION to avoid
      # duplicate Make target warnings.
      buildFlags = (old.buildFlags or [ ]) ++ [
        "KBUILD_BUILD_VERSION=40-duranium-nixos"
      ];

      postPatch = (old.postPatch or "") + ''
        echo "Applying Exynos 9810 r39 patch stack from APKBUILD (--fuzz=0)..."
        ${lib.concatMapStringsSep "\n" (p: ''
          echo "  patch: ${p}"
          patch -p1 --fuzz=0 < "${kernelFiles}/${p}"
        '') patchFiles}${lib.optionalString (extraPatchPaths != [ ]) ("\n" + lib.concatMapStringsSep "\n" (p: ''
          echo "  extra patch: ${baseNameOf (toString p)}"
          patch -p1 --fuzz=0 < "${p}"
        '') extraPatchPaths)}${lib.optionalString enableDisplayPort (
          "\n        echo \"  opt-in DisplayPort scaffold: 0002-drm-exynos9810-dp-scaffold.patch\"\n"
          + "        patch -p1 --fuzz=0 < \"${dpScaffoldPatch}\""
        )}

        # Mirror APKBUILD prepare(): inject LTE audio modules and headphone DTSI
        # directly from the repo without duplicating source files.
        cp "${kernelFiles}/gtactive3lte_transport64.c" sound/soc/samsung/
        ${if enableSpeakerExperimental
          then ''cp "${speakerOptinSource}" sound/soc/samsung/t575_tas2562_e10_optin.c''
          else ''cp "${kernelFiles}/t575_tas2562_locked.c" sound/soc/samsung/''}

        cat >> sound/soc/samsung/Makefile <<'EOF'
obj-$(CONFIG_SND_SOC_SAMSUNG_GTACTIVE3_RT5665) += snd-soc-gtactive3lte-transport64.o
snd-soc-gtactive3lte-transport64-y := gtactive3lte_transport64.o
obj-$(CONFIG_SND_SOC_SAMSUNG_GTACTIVE3_RT5665) += t575-tas2562-safeactive.o
${speakerMakefileLine}
EOF

        cp "${kernelFiles}/t575-headphones.dtsi" arch/arm64/boot/dts/exynos/
        printf '\n#include "t575-headphones.dtsi"\n' \
          >> arch/arm64/boot/dts/exynos/exynos9810-gtactive3.dts
      '';

      # Verify Kbuild's actual kernel.release before postInstall cleans buildRoot.
      preInstall = (old.preInstall or "") + ''
        actualRelease="$(cat "$buildRoot/include/config/kernel.release")"
        echo "Verified Kbuild kernel.release: $actualRelease (expected ${modDirVersion})"
        if [ "$actualRelease" != "${modDirVersion}" ]; then
          echo "ERROR: Kbuild kernel.release ($actualRelease) != modDirVersion (${modDirVersion})" >&2
          exit 1
        fi
      '';

      # Validate uncompressed Image, both Active3 DTBs, and the split `modules`
      # output populated by `modules_install`.
      postInstall = patchedPostInstall + ''
        if [ -f arch/arm64/boot/Image ] && [ ! -f "$out/Image" ]; then
          cp arch/arm64/boot/Image "$out/Image"
        fi
        mkdir -p "$out/dtbs/exynos"
        for dtb in ${lib.concatStringsSep " " allDtbs}; do
          if [ -f "arch/arm64/boot/dts/exynos/$dtb" ] && [ ! -f "$out/dtbs/exynos/$dtb" ]; then
            cp "arch/arm64/boot/dts/exynos/$dtb" "$out/dtbs/exynos/$dtb"
          fi
        done

        echo "Validating Exynos 9810 kernel build outputs..."
        test -s "$out/Image" || { echo "ERROR: missing or empty $out/Image" >&2; exit 1; }
        for dtb in ${lib.concatStringsSep " " allDtbs}; do
          test -s "$out/dtbs/exynos/$dtb" || {
            echo "ERROR: missing or empty $out/dtbs/exynos/$dtb" >&2
            exit 1
          }
        done

        if [ ! -v modules ] || [ -z "''${modules:-}" ]; then
          echo "ERROR: split 'modules' output is missing (is CONFIG_MODULES=y parsed?)" >&2
          exit 1
        fi
        modDir="$modules/lib/modules/${modDirVersion}"
        test -d "$modDir" || { echo "ERROR: missing module directory $modDir" >&2; exit 1; }
        test -s "$modDir/modules.order" || { echo "ERROR: missing or empty $modDir/modules.order" >&2; exit 1; }
        test -f "$modDir/modules.builtin" || { echo "ERROR: missing $modDir/modules.builtin" >&2; exit 1; }
        test -f "$modDir/modules.cer" || { echo "ERROR: missing $modDir/modules.cer" >&2; exit 1; }
        test -d "$modDir/kernel" || { echo "ERROR: missing $modDir/kernel" >&2; exit 1; }

        modCount="$(find "$modDir/kernel" -type f \( -name '*.ko' -o -name '*.ko.zst' -o -name '*.ko.xz' -o -name '*.ko.gz' \) | wc -l)"
        echo "Validated module inventory under $modDir/kernel: $modCount module file(s)"
        if [ "$modCount" -le 0 ]; then
          echo "ERROR: no compiled kernel modules found under $modDir/kernel" >&2
          exit 1
        fi
      '';

      # Avoid stripping / breaking module metadata beyond Kbuild's own settings.
      # Note on patchelf warnings seen in CI run 51951853650:
      # shrinkRpath logs 128 "wrong ELF type" warnings on relocatable
      # $dev/lib/modules/<ver>/build/drivers/firmware/efi/libstub/*.o objects
      # and 2 ".dynamic" warnings on static $dev/lib/modules/<ver>/build/vmlinux.
      # Zero warnings occurred in $out (Image/dtbs) or on modules; keep fixupPhase
      # enabled so host tools under $dev/.../scripts/ keep valid RPATHs and shebangs.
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
    } // lib.optionalAttrs enableDisplayPort {
      # Independently enable the opt-in Exynos 9810 DP scaffold module only
      # when enableDisplayPort = true (never affects baseline or USB builds).
      postConfigure = (old.postConfigure or "") + ''
        echo "CONFIG_DRM_EXYNOS9810_DP=m" >> "$buildRoot/.config"
        make -C . O="$buildRoot" ARCH=arm64 olddefconfig
      '';
    });
in
kernel
