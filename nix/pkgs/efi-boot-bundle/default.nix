{ lib
, coreutils
, runCommand
, nixosSystem
, entryName ? "duranium-nixos-n1"
, entryTitle ? "Duranium NixOS N1 (SM-T575 Experimental)"
, dtbVariant ? "gtactive3"
}:

let
  cfg = nixosSystem.config;
  kernel = cfg.boot.kernelPackages.kernel;
  initrd = cfg.system.build.initialRamdisk;
  toplevel = cfg.system.build.toplevel;
  kernelParams = lib.concatStringsSep " " cfg.boot.kernelParams;
  dtbRel = "dtbs/exynos/exynos9810-${dtbVariant}.dtb";
in
# Assembles a standalone, additive EFI boot bundle for systemd-boot under the
# existing chain: S-Boot -> uniLoader -> U-Boot -> systemd-boot -> Linux.
# Uses a dedicated directory and separate loader entry so existing Alpine/r39
# and r35 recovery entries remain completely untouched.
runCommand "duranium-efi-bundle-${entryName}"
  {
    nativeBuildInputs = [ coreutils ];
    passthru = {
      inherit entryName entryTitle dtbVariant kernel initrd toplevel;
    };
    meta = {
      description = "Additive systemd-boot EFI artifact bundle for ${entryTitle}";
      platforms = [ "aarch64-linux" ];
    };
  }
  ''
    set -euo pipefail
    mkdir -p "$out/EFI/duranium-nixos/${entryName}" "$out/loader/entries"

    cp "${kernel}/Image" "$out/EFI/duranium-nixos/${entryName}/Image"
    cp "${initrd}/${cfg.system.boot.loader.initrdFile}" \
      "$out/EFI/duranium-nixos/${entryName}/initrd"
    cp "${kernel}/${dtbRel}" \
      "$out/EFI/duranium-nixos/${entryName}/exynos9810-${dtbVariant}.dtb"

    cat > "$out/loader/entries/${entryName}.conf" <<EOF
title      ${entryTitle}
version    ${cfg.system.nixos.label}
sort-key   z-duranium-nixos-experimental
linux      /EFI/duranium-nixos/${entryName}/Image
initrd     /EFI/duranium-nixos/${entryName}/initrd
devicetree /EFI/duranium-nixos/${entryName}/exynos9810-${dtbVariant}.dtb
options    init=${toplevel}/init ${kernelParams}
EOF

    cat > "$out/manifest.txt" <<EOF
entry=${entryName}
title=${entryTitle}
dtb=exynos9810-${dtbVariant}.dtb
kernel_version=${kernel.version}
kernel_moddir=${kernel.modDirVersion}
kernel_base_rev=${kernel.baseRev}
toplevel=${toplevel}
initrd_file=${cfg.system.boot.loader.initrdFile}
kernel_params=${kernelParams}
EOF

    (
      cd "$out"
      find EFI loader manifest.txt -type f | sort | xargs sha256sum > SHA256SUMS
    )
  ''
