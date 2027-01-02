{ lib
, closureInfo
, coreutils
, e2fsprogs
, fakeroot
, gnutar
, python3
, runCommand
, zstd
, nixosSystem
, label ? "nixos-t575"
, imageSizeMiB ? null
, freePercent ? 20
, minFreeMiB ? 1024
, alignMiB ? 64
, journalSizeMiB ? 64
, maxImageSizeMiB ? null
, deduplicateStore ? true
}:

let
  toplevel = nixosSystem.config.system.build.toplevel;
  rootfsClosure = closureInfo { rootPaths = [ toplevel ]; };
in
# Produces an offline, deployable, sparse ext4 root filesystem image containing
# the NixOS system closure and /nix/store registration data.
#
# Sizing model (when imageSizeMiB == null):
#   - Optionally deduplicates identical immutable regular files inside
#     $root/nix/store via hard links (matching mode/uid/gid/size/SHA-256,
#     files >= 4 KiB, link count capped safely at 32000 < EXT4_LINK_MAX).
#   - Walks the staged tree with lstat() tracking unique (st_dev, st_ino) so
#     hard links are counted once (and cross-checks against `du -sB 4096`).
#   - Accounts for 4 KiB file blocks, directory blocks, non-inline symlinks,
#     ext4 inode table (256 B/inode with +25% / +65536 free-inode headroom),
#     explicit journal size, and filesystem metadata/resize_inode overhead.
#   - Adds max(freePercent%, minFreeMiB) additional capacity and rounds up to
#     alignMiB (default 64 MiB).
#   - Fails clearly if calculated size exceeds maxImageSizeMiB.
#   - Enables resize_inode + metadata_csum for subsequent resize2fs expansion.
#   - Validates the populated image with `e2fsck -fn`.
#
# SAFETY: never touches any physical device or Android partition.
runCommand "duranium-${label}-ext4-${nixosSystem.config.system.nixos.label}.img"
  {
    nativeBuildInputs = [
      coreutils
      e2fsprogs
      fakeroot
      gnutar
      python3
      zstd
    ];
    passthru = {
      inherit label toplevel freePercent minFreeMiB alignMiB journalSizeMiB maxImageSizeMiB deduplicateStore;
    };
    meta = {
      description = "Deployable auto-sized sparse ext4 root filesystem image for Duranium NixOS (${label})";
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
             "$root/var/lib/duranium" \
             "$root/proc" "$root/sys" "$root/dev" "$root/run" "$root/tmp"

    echo "Copying Nix closure into staging root (preserving hard links)..."
    while IFS= read -r storePath; do
      cp -a --preserve=links "$storePath" "$root/nix/store/"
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

    # Enforce canonical rootfs permissions before packaging (prevents mode drift
    # and guarantees sticky-bit /tmp). Ownership is normalized to 0:0 via
    # fakeroot during mkfs.ext4 -d below so builder UID 1000:100 never leaks.
    chmod 0755 "$root" "$root/nix" "$root/nix/store" "$root/nix/var" \
      "$root/nix/var/nix" "$root/nix/var/nix/profiles" "$root/nix/var/nix/db" \
      "$root/boot" "$root/boot/loader" "$root/boot/loader/entries" \
      "$root/etc" "$root/var" "$root/var/lib" "$root/var/lib/firmware" \
      "$root/var/lib/duranium" "$root/proc" "$root/sys" "$root/dev" "$root/run"
    chmod 1777 "$root/tmp"
    chmod 0644 "$root/nix-path-registration" "$root/etc/NIXOS" "$root/etc/duranium-nixos-release"

    # Optional safe Nix store deduplication (immutable files >= 4 KiB only)
    # plus exact unique-inode block/inode accounting.
    du_blocks="$(du -sB 4096 --one-file-system "$root" | awk '{print $1}')"
    sizing_vars="$TMPDIR/sizing.env"
    python3 - "$root" "$du_blocks" \
      "${if deduplicateStore then "1" else "0"}" \
      "${if imageSizeMiB == null then "0" else toString imageSizeMiB}" \
      "${toString freePercent}" \
      "${toString minFreeMiB}" \
      "${toString alignMiB}" \
      "${toString journalSizeMiB}" \
      "${if maxImageSizeMiB == null then "0" else toString maxImageSizeMiB}" > "$sizing_vars" <<'PY'
import hashlib
import math
import os
import stat
import subprocess
import sys
from collections import defaultdict

root = sys.argv[1]
du_pre_blocks = int(sys.argv[2])
do_dedup = sys.argv[3] == "1"
fixed_mib = int(sys.argv[4])
free_pct = int(sys.argv[5])
min_free_mib = int(sys.argv[6])
align_mib = int(sys.argv[7])
journal_mib = int(sys.argv[8])
max_mib = int(sys.argv[9])

BLOCK = 4096
INODE_SIZE = 256
MAX_LINK_COUNT = 32000  # conservative cap well below EXT4_LINK_MAX (65000)

def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()

def replace_with_hardlink(src, dst):
    parent = os.path.dirname(dst)
    parent_st = os.lstat(parent)
    parent_mode = stat.S_IMODE(parent_st.st_mode)
    restore_mode = (parent_mode & 0o200) == 0
    tmp = os.path.join(parent, f".duranium-dedup-{os.getpid()}-{os.path.basename(dst)}")
    try:
        if restore_mode:
            os.chmod(parent, parent_mode | 0o200)
        if os.path.lexists(tmp):
            os.unlink(tmp)
        os.link(src, tmp)
        os.replace(tmp, dst)
    finally:
        if os.path.lexists(tmp):
            try:
                os.unlink(tmp)
            except OSError:
                pass
        if restore_mode:
            os.chmod(parent, parent_mode)

dedup_files = 0
dedup_bytes = 0
if do_dedup:
    store_root = os.path.join(root, "nix", "store")
    candidates = defaultdict(list)
    for dirpath, _, filenames in os.walk(store_root, followlinks=False):
        for fn in filenames:
            p = os.path.join(dirpath, fn)
            try:
                st = os.lstat(p)
            except OSError:
                continue
            if not stat.S_ISREG(st.st_mode) or st.st_size < BLOCK:
                continue
            key = (st.st_size, stat.S_IMODE(st.st_mode), st.st_uid, st.st_gid)
            candidates[key].append((p, st.st_dev, st.st_ino))

    for key, entries in candidates.items():
        unique_inodes = {(dev, ino) for _, dev, ino in entries}
        if len(unique_inodes) < 2:
            continue
        size = key[0]
        by_hash = defaultdict(list)
        ino_hash = {}
        for p, dev, ino in entries:
            idkey = (dev, ino)
            if idkey not in ino_hash:
                try:
                    ino_hash[idkey] = sha256_file(p)
                except OSError:
                    continue
            by_hash[ino_hash[idkey]].append((p, dev, ino))

        for _, group in by_hash.items():
            # Keep one canonical inode per <= MAX_LINK_COUNT links
            canon_path, canon_dev, canon_ino = group[0]
            canon_links = os.lstat(canon_path).st_nlink
            linked_inodes = {(canon_dev, canon_ino)}
            for p, dev, ino in group[1:]:
                if (dev, ino) in linked_inodes:
                    continue
                if canon_links >= MAX_LINK_COUNT:
                    canon_path, canon_dev, canon_ino = p, dev, ino
                    canon_links = os.lstat(canon_path).st_nlink
                    linked_inodes.add((canon_dev, canon_ino))
                    continue
                try:
                    replace_with_hardlink(canon_path, p)
                    canon_links += 1
                    dedup_files += 1
                    dedup_bytes += ((size + BLOCK - 1) // BLOCK) * BLOCK
                except OSError as exc:
                    print(f"WARN: dedup skipped {p}: {exc}", file=sys.stderr)

# Re-measure du after deduplication so saved blocks actually lower the image size.
if dedup_files > 0:
    du_out = subprocess.check_output(
        ["du", "-sB", str(BLOCK), "--one-file-system", root],
        text=True,
    )
    du_blocks = int(du_out.split()[0])
else:
    du_blocks = du_pre_blocks

# Walk complete staged tree to compute exact unique-inode block & inode needs.
seen = set()
data_blocks = 0
dir_blocks = 0
symlink_blocks = 0
reg_files = 0
dirs = 0
symlinks = 0
other_nodes = 0
hardlinked_refs = 0

for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
    dirs += 1
    # Conservative ext4 directory block estimate (64 B avg dirent incl. alignment/HTree)
    entry_count = len(dirnames) + len(filenames) + 2
    dir_blocks += max(1, (entry_count * 64 + BLOCK - 1) // BLOCK)
    try:
        dst = os.lstat(dirpath)
        seen.add((dst.st_dev, dst.st_ino))
    except OSError:
        pass
    for fn in filenames:
        p = os.path.join(dirpath, fn)
        st = os.lstat(p)
        key = (st.st_dev, st.st_ino)
        if key in seen:
            hardlinked_refs += 1
            continue
        seen.add(key)
        if stat.S_ISREG(st.st_mode):
            reg_files += 1
            data_blocks += (st.st_size + BLOCK - 1) // BLOCK
        elif stat.S_ISLNK(st.st_mode):
            symlinks += 1
            if st.st_size > 60:
                symlink_blocks += 1
        else:
            other_nodes += 1

unique_inodes = len(seen)
# Guarantee >= 25% or +65536 free inodes for on-device updates and temp files.
target_inodes = unique_inodes + max(65536, unique_inodes // 4)
# Round up to multiple of 1024 for neat block-group alignment.
target_inodes = ((target_inodes + 1023) // 1024) * 1024

used_blocks = max(du_blocks, data_blocks + dir_blocks + symlink_blocks)
used_bytes = used_blocks * BLOCK
inode_table_bytes = target_inodes * INODE_SIZE
journal_bytes = journal_mib * 1024 * 1024
# Metadata overhead: superblocks, group descriptors, bitmaps, resize_inode, flex_bg.
metadata_overhead_bytes = (used_bytes // 50) + (32 * 1024 * 1024)
# Account for 1% reserved root blocks (-m 1) plus extent/htree slack.
raw_needed_bytes = used_bytes + inode_table_bytes + journal_bytes + metadata_overhead_bytes
extra_bytes = max((raw_needed_bytes * free_pct) // 100, min_free_mib * 1024 * 1024)
total_bytes = int(math.ceil((raw_needed_bytes + extra_bytes) * 1.02))

align_bytes = align_mib * 1024 * 1024
calc_mib = (((total_bytes + align_bytes - 1) // align_bytes) * align_bytes) // (1024 * 1024)
if fixed_mib > 0:
    calc_mib = fixed_mib

if max_mib > 0 and calc_mib > max_mib:
    print(
        f"ERROR: calculated rootfs size {calc_mib} MiB exceeds target partition limit "
        f"{max_mib} MiB (raw_needed={raw_needed_bytes // (1024*1024)} MiB, "
        f"used_data={used_bytes // (1024*1024)} MiB, unique_inodes={unique_inodes})",
        file=sys.stderr,
    )
    sys.exit(2)

print(f"DEDUP_FILES={dedup_files}")
print(f"DEDUP_BYTES={dedup_bytes}")
print(f"STAGED_USED_BLOCKS={used_blocks}")
print(f"STAGED_USED_BYTES={used_bytes}")
print(f"STAGED_DU_BLOCKS={du_blocks}")
print(f"STAGED_UNIQUE_INODES={unique_inodes}")
print(f"STAGED_HARDLINK_REFS={hardlinked_refs}")
print(f"STAGED_REG_FILES={reg_files}")
print(f"STAGED_DIRS={dirs}")
print(f"STAGED_SYMLINKS={symlinks}")
print(f"TARGET_INODES={target_inodes}")
print(f"INODE_TABLE_BYTES={inode_table_bytes}")
print(f"JOURNAL_BYTES={journal_bytes}")
print(f"METADATA_OVERHEAD_BYTES={metadata_overhead_bytes}")
print(f"EXTRA_FREE_BYTES={extra_bytes}")
print(f"CALCULATED_MIB={calc_mib}")
PY
    source "$sizing_vars"

    echo "=== ROOTFS AUTO-SIZING SUMMARY (${label}) ==="
    echo "  dedup_files_linked:      $DEDUP_FILES"
    echo "  dedup_bytes_saved:       $DEDUP_BYTES"
    echo "  staged_used_bytes:       $STAGED_USED_BYTES ($((STAGED_USED_BYTES / 1048576)) MiB)"
    echo "  staged_du_blocks_4k:     $STAGED_DU_BLOCKS"
    echo "  staged_unique_inodes:    $STAGED_UNIQUE_INODES (hardlink refs: $STAGED_HARDLINK_REFS)"
    echo "  target_inodes:           $TARGET_INODES"
    echo "  inode_table_bytes:       $INODE_TABLE_BYTES ($((INODE_TABLE_BYTES / 1048576)) MiB)"
    echo "  journal_bytes:           $JOURNAL_BYTES (${toString journalSizeMiB} MiB)"
    echo "  metadata_overhead_bytes: $METADATA_OVERHEAD_BYTES ($((METADATA_OVERHEAD_BYTES / 1048576)) MiB)"
    echo "  extra_free_allowance:    $EXTRA_FREE_BYTES ($((EXTRA_FREE_BYTES / 1048576)) MiB)"
    echo "  calculated_image_mib:    $CALCULATED_MIB MiB (aligned to ${toString alignMiB} MiB)"

    # Create a sparse 4K-block ext4 image supporting subsequent resize2fs expansion.
    # Run under fakeroot with chown -Rh 0:0 and -E root_owner=0:0 so builder
    # UID/GID (e.g. 1000:100 on CI runners) never leaks into the ext4 image.
    img="$TMPDIR/rootfs.img"
    truncate -s "''${CALCULATED_MIB}M" "$img"
    fakeroot -- sh -eu -c '
      chown -Rh 0:0 "$1"
      mkfs.ext4 -F \
        -b 4096 \
        -I 256 \
        -J "size=$2" \
        -m 1 \
        -N "$3" \
        -O resize_inode,metadata_csum \
        -E root_owner=0:0 \
        -L "$4" \
        -d "$1" \
        "$5"
    ' _ "$root" "${toString journalSizeMiB}" "$TARGET_INODES" "${label}" "$img"

    echo "=== VERIFYING EXT4 FILESYSTEM WITH e2fsck -fn ==="
    e2fsck -fn "$img"

    echo "=== VERIFYING ROOTFS OWNERSHIP & PERMISSIONS (UID:GID 0:0, /tmp 1777) ==="
    python3 - "$img" <<'AUDIT'
import re
import subprocess
import sys

img = sys.argv[1]

def debugfs_cmd(cmd):
    return subprocess.check_output(["debugfs", "-R", cmd, img], text=True, stderr=subprocess.DEVNULL)

def check_stat(path, expect_mode_oct=None):
    out = debugfs_cmd(f"stat {path}")
    m_mode = re.search(r"Mode:\s+([0-7]+)", out)
    m_uid = re.search(r"User:\s+(\d+)", out)
    m_gid = re.search(r"Group:\s+(\d+)", out)
    assert m_mode and m_uid and m_gid, f"Could not parse debugfs stat for {path}:\n{out}"
    mode = m_mode.group(1)[-4:].zfill(4)
    uid = int(m_uid.group(1))
    gid = int(m_gid.group(1))
    if uid != 0 or gid != 0:
        raise SystemExit(f"ERROR: {path} has non-root ownership {uid}:{gid} (expected 0:0)")
    if expect_mode_oct is not None and mode != expect_mode_oct:
        raise SystemExit(f"ERROR: {path} has mode {mode} (expected {expect_mode_oct})")
    print(f"  OK {path}: uid={uid} gid={gid} mode={mode}")

check_stat("/", "0755")
check_stat("/tmp", "1777")
check_stat("/nix", "0755")
check_stat("/nix/store", "0755")
check_stat("/etc", "0755")
check_stat("/nix-path-registration", "0644")

# Audit ALL top-level entries and ALL /nix/store direct children for UID/GID 0:0.
bad = 0
checked = 0
for parent in ["/", "/etc", "/nix/var/nix/profiles", "/nix/store"]:
    ls_out = debugfs_cmd(f"ls -l {parent}")
    for line in ls_out.splitlines():
        parts = line.split()
        if len(parts) < 8 or not parts[0].isdigit():
            continue
        uid, gid = int(parts[2]), int(parts[3])
        name = parts[-1]
        if name in (".", "..", "lost+found"):
            continue
        checked += 1
        if uid != 0 or gid != 0:
            print(f"ERROR: {parent}/{name} owned by {uid}:{gid} (expected 0:0)", file=sys.stderr)
            bad += 1
            if bad >= 20:
                break
    if bad >= 20:
        break
if bad:
    raise SystemExit(f"ERROR: found {bad}+ non-root objects in rootfs image")
print(f"  OK audited {checked} entries across /, /etc, /nix/var/nix/profiles, /nix/store: 0 non-root")
AUDIT

    echo "=== EXT4 SUPERBLOCK SUMMARY ==="
    dumpe2fs -h "$img" 2>/dev/null | grep -E '^(Filesystem volume name|Filesystem features|Block size|Block count|Free blocks|Reserved block count|Inode count|Free inodes|Journal size):'

    # Emit uncompressed sparse image at $out; CI compresses with zstd and checksums.
    mv "$img" "$out"
  ''
