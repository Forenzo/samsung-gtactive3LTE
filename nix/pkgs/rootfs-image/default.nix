{ lib
, closureInfo
, coreutils
, e2fsprogs
, gnutar
, runCommand
, zstd
, nixosSystem
, label ? "nixos-t575"
, imageSizeMiB ? 4096
}:

let
  toplevel = nixosSystem.config.system.build.toplevel;
  rootfsClosure = closureInfo { rootPaths = [ toplevel ]; };
in
# Produces an offline, deployable ext4 root filesystem image containing the
# NixOS system closure and /nix/store registration data.
# SAFETY: never touches any physical device or Android partition.
runCommand "duranium-${label}-ext4-${nixosSystem.config.system.nixos.label}.img"
  {
    nativeBuildInputs = [
      coreutils
      e2fsprogs
      gnutar
      zstd
    ];
    passthru = {
      inherit label imageSizeMiB toplevel;
    };
    meta = {
      description = "Deployable ext4 root filesystem image for Duranium NixOS (${label})";
      platforms = [ "aarch64-linux" ];
    };
  }
  ''
    set -euo pipefail
    root="$TMPDIR/root"
    mkdir -p "$root/nix/store" \
             "$root/nix/var/nix/profiles" \
             "$root/nix/var/nix/db" \
             "$root/boot/loader/entries" \
             "$root/etc" \
             "$root/var/lib/firmware" \
             "$root/proc" "$root/sys" "$root/dev" "$root/run" "$root/tmp"

    echo "Copying Nix closure into staging root..."
    while IFS= read -r storePath; do
      cp -a "$storePath" "$root/nix/store/"
    done < "${rootfsClosure}/store-paths"

    cp "${rootfsClosure}/registration" "$root/nix-path-registration"
    ln -s "${toplevel}" "$root/nix/var/nix/profiles/system-1-link"
    ln -s system-1-link "$root/nix/var/nix/profiles/system"

    # Marker read by NixOS stage-2 activation.
    touch "$root/etc/NIXOS"

    # Record build provenance inside the image (no secrets, no IPs).
    cat > "$root/etc/duranium-nixos-release" <<EOF
VARIANT=${label}
SYSTEM_LABEL=${nixosSystem.config.system.nixos.label}
KERNEL_VERSION=${nixosSystem.config.boot.kernelPackages.kernel.version}
KERNEL_MODDIR=${nixosSystem.config.boot.kernelPackages.kernel.modDirVersion}
TOPLEVEL=${toplevel}
EOF

    # Create a 4K-block ext4 filesystem matching the tablet's 4096-byte UFS
    # logical sectors. Reserve modest headroom so the image remains writable.
    img="$TMPDIR/rootfs.img"
    truncate -s ${toString imageSizeMiB}M "$img"
    mkfs.ext4 -F -b 4096 -L "${label}" -d "$root" "$img"

    # Emit uncompressed image at $out; CI compresses with zstd and checksums.
    mv "$img" "$out"
  ''
