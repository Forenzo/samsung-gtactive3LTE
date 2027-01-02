#!/usr/bin/env python3
"""Duranium N3 Internal UFS USB-C Deployment Utility (macOS Apple Silicon + Linux).

Deploys a verified Duranium NixOS N3 loop-backed ext4 image into the existing
LUKS2-encrypted Alpine root backing filesystem (loop0p6 inside /dev/sda31) and
installs an additive systemd-boot entry while keeping Alpine as the default.

Safety guarantees:
  - Default mode is strictly READ-ONLY (--preflight).
  - Never modifies /dev/sda or /dev/sda31 partition tables.
  - Never replaces /boot/EFI/BOOT, /boot/EFI/systemd, or /boot/loader/loader.conf.
  - Never embeds plaintext passwords or private keys.
  - Never auto-reboots the tablet.
  - Performs Linux filesystem operations strictly on the tablet over SSH.
  - Requires explicit operator confirmation before writing to internal storage.

Dependencies:
  - Python 3.9+ standard library only (no pip packages required).
  - OpenSSH client (`ssh`) and `shasum` / `sha256sum`.
  - Optional: `rsync` (otherwise falls back to built-in resumable SSH streaming).
"""
from __future__ import annotations

import argparse
import hashlib
import os
import pathlib
import platform
import re
import shlex
import shutil
import subprocess
import sys
import time
from typing import Optional

ROOTFS_NAME = "duranium-nixos-n3-sm-t575-rootfs-ext4.img.zst"
EFI_TAR_NAME = "duranium-nixos-n3-sm-t575-efi-bundle.tar.zst"
ENTRY_NAME = "duranium-nixos-n3"
DEFAULT_KEY = pathlib.Path.home() / ".ssh" / "id_ed25519_gta3_usb"
DEFAULT_KNOWN_HOSTS = pathlib.Path.home() / ".ssh" / "known_hosts_gta3"
DEFAULT_REMOTE_DIR = "/duranium-nixos"
DEFAULT_REMOTE_IMG = f"{DEFAULT_REMOTE_DIR}/nixos-n3.img"
DEFAULT_REMOTE_STAGING = f"{DEFAULT_REMOTE_DIR}/.staging"
MIN_BACKING_FREE_GIB = 4.0
CONFIRM_TOKEN = "INSTALL-N3-UFS"


def log(stage: str, msg: str) -> None:
    print(f"[{stage}] {msg}", flush=True)


def run_local(cmd: list[str], *, check: bool = True, capture: bool = False) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        check=check,
        text=True,
        capture_output=capture,
    )


def check_host_dependencies() -> dict[str, Optional[str]]:
    log("1/14", f"Checking host dependencies ({platform.system()} {platform.machine()})...")
    tools: dict[str, Optional[str]] = {}
    for name in ("ssh", "ssh-keygen"):
        path = shutil.which(name)
        if not path:
            raise RuntimeError(f"Required tool missing: {name}. Install OpenSSH (built into macOS).")
        tools[name] = path
    tools["rsync"] = shutil.which("rsync")
    tools["networksetup"] = shutil.which("networksetup")
    tools["ifconfig"] = shutil.which("ifconfig")
    tools["zstd"] = shutil.which("zstd")
    log(
        "1/14",
        "OK ssh=%s rsync=%s zstd=%s"
        % (tools["ssh"], tools["rsync"] or "(fallback: python-ssh)", tools["zstd"] or "(tablet-side)"),
    )
    return tools


def discover_usb_interface(explicit_iface: Optional[str]) -> Optional[str]:
    if explicit_iface:
        return explicit_iface
    if platform.system() == "Darwin" and shutil.which("networksetup"):
        res = run_local(["networksetup", "-listallhardwareports"], check=False, capture=True)
        port = None
        for line in res.stdout.splitlines():
            line = line.strip()
            if line.startswith("Hardware Port:"):
                port = line.split(":", 1)[1].strip()
            elif line.startswith("Device:") and port:
                dev = line.split(":", 1)[1].strip()
                if any(tok in port.lower() for tok in ("usb", "ncm", "rndis", "ethernet gadget", "galaxy", "samsung", "linux")):
                    if _iface_has_carrier(dev):
                        return dev
                port = None
    elif shutil.which("ip"):
        res = run_local(["ip", "-o", "link", "show"], check=False, capture=True)
        for line in res.stdout.splitlines():
            m = re.match(r"\d+:\s+([^:@]+):", line)
            if m:
                dev = m.group(1)
                if dev.startswith(("usb", "enx", "enp")) and "LOWER_UP" in line:
                    return dev
    return None


def _iface_has_carrier(dev: str) -> bool:
    if not shutil.which("ifconfig"):
        return False
    res = run_local(["ifconfig", dev], check=False, capture=True)
    if res.returncode != 0:
        return False
    return "status: active" in res.stdout or "<UP," in res.stdout


def discover_target_host(explicit_host: Optional[str], iface: Optional[str]) -> str:
    if explicit_host:
        return explicit_host
    env_addr = os.environ.get("GTA3_CONSOLE_ADDR")
    if env_addr:
        return env_addr
    # Try reusing link-local IPv6 peer hint on the detected USB interface.
    if iface and shutil.which("ndp"):
        res = run_local(["ndp", "-an"], check=False, capture=True)
        for line in res.stdout.splitlines():
            if line.startswith("fe80::") and f"%{iface}" in line:
                addr = line.split()[0]
                return addr
    raise RuntimeError(
        "Could not auto-detect tablet SSH address. Set GTA3_CONSOLE_ADDR or pass --host <addr> "
        "(and --interface <enX> on macOS if using link-local IPv6). "
        "Note: you can also check `scripts/tab-ssh --where`."
    )


def build_ssh_base(host: str, user: str, key: pathlib.Path, known_hosts: pathlib.Path) -> list[str]:
    opts = [
        "ssh",
        "-o", "IdentitiesOnly=yes",
        "-o", "BatchMode=yes",
        "-o", "ConnectTimeout=10",
        "-o", f"UserKnownHostsFile={known_hosts}",
        "-o", "StrictHostKeyChecking=accept-new",
        "-o", "ServerAliveInterval=5",
        "-o", "ServerAliveCountMax=3",
    ]
    if key.is_file():
        opts += ["-i", str(key)]
    opts.append(f"{user}@{host}")
    return opts


def ssh_run(
    ssh_base: list[str],
    remote_cmd: str,
    *,
    check: bool = True,
    capture: bool = True,
    timeout: Optional[int] = None,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ssh_base + [remote_cmd],
        check=check,
        text=True,
        capture_output=capture,
        timeout=timeout,
    )


def verify_local_artifacts(artifacts_dir: pathlib.Path) -> dict[str, tuple[pathlib.Path, str, int]]:
    log("6/14", f"Verifying local artifacts and SHA256SUMS in {artifacts_dir}...")
    sums_file = artifacts_dir / "SHA256SUMS"
    if not sums_file.is_file():
        raise RuntimeError(f"Missing SHA256SUMS in {artifacts_dir}")

    expected: dict[str, str] = {}
    for line in sums_file.read_text().splitlines():
        parts = line.strip().split()
        if len(parts) >= 2 and re.fullmatch(r"[0-9a-fA-F]{64}", parts[0]):
            expected[pathlib.PurePosixPath(parts[-1]).name] = parts[0].lower()

    verified: dict[str, tuple[pathlib.Path, str, int]] = {}
    for fname in (ROOTFS_NAME, EFI_TAR_NAME):
        fpath = artifacts_dir / fname
        if not fpath.is_file():
            raise RuntimeError(f"Missing required artifact: {fpath}")
        if fname not in expected:
            raise RuntimeError(f"{fname} not listed in SHA256SUMS")
        h = hashlib.sha256()
        total = fpath.stat().st_size
        done = 0
        with fpath.open("rb") as f:
            while True:
                chunk = f.read(4 * 1024 * 1024)
                if not chunk:
                    break
                h.update(chunk)
                done += len(chunk)
        digest = h.hexdigest()
        if digest != expected[fname]:
            raise RuntimeError(f"SHA256 mismatch for {fname}: got {digest}, expected {expected[fname]}")
        verified[fname] = (fpath, digest, total)
        log("6/14", f"  OK {fname}: {total / (1024*1024):.1f} MiB sha256={digest[:16]}...")
    return verified


def remote_sha256(ssh_base: list[str], remote_path: str) -> Optional[str]:
    res = ssh_run(
        ssh_base,
        f"if [ -f {shlex.quote(remote_path)} ]; then sha256sum {shlex.quote(remote_path)} | awk '{{print $1}}'; fi",
        check=False,
    )
    val = res.stdout.strip()
    return val.lower() if re.fullmatch(r"[0-9a-fA-F]{64}", val) else None


def transfer_file_resumable(
    ssh_base: list[str],
    local_path: pathlib.Path,
    remote_path: str,
    expected_sha: str,
    has_rsync: bool,
) -> None:
    total = local_path.stat().st_size
    ssh_run(ssh_base, f"mkdir -p {shlex.quote(str(pathlib.PurePosixPath(remote_path).parent))}")

    existing_sha = remote_sha256(ssh_base, remote_path)
    if existing_sha == expected_sha:
        log("8/14", f"  Already present & verified: {remote_path} (skipping upload)")
        return

    res = ssh_run(
        ssh_base,
        f"if [ -f {shlex.quote(remote_path)} ]; then wc -c < {shlex.quote(remote_path)}; else echo 0; fi",
    )
    offset = int(res.stdout.strip() or "0")
    if offset > total:
        log("8/14", f"  Remote file larger than local ({offset} > {total}); restarting upload")
        ssh_run(ssh_base, f"rm -f {shlex.quote(remote_path)}")
        offset = 0

    if has_rsync and offset == 0:
        ssh_cmd_str = " ".join(shlex.quote(x) for x in ssh_base[:-1])
        target = ssh_base[-1]
        log("8/14", f"  Uploading {local_path.name} via rsync...")
        run_local(["rsync", "-P", "--partial", "-e", ssh_cmd_str, str(local_path), f"{target}:{remote_path}"])
    else:
        log("8/14", f"  Streaming {local_path.name} from byte {offset}/{total}...")
        start = time.monotonic()
        sent = offset
        remote_cmd = (
            f"dd of={shlex.quote(remote_path)} bs=4M oflag=append conv=notrunc 2>/dev/null || "
            f"cat >> {shlex.quote(remote_path)}"
            if offset > 0
            else f"cat > {shlex.quote(remote_path)}"
        )
        proc = subprocess.Popen(ssh_base + [remote_cmd], stdin=subprocess.PIPE)
        assert proc.stdin is not None
        try:
            with local_path.open("rb") as f:
                if offset:
                    f.seek(offset)
                last_print = 0.0
                while True:
                    chunk = f.read(1024 * 1024)
                    if not chunk:
                        break
                    proc.stdin.write(chunk)
                    sent += len(chunk)
                    now = time.monotonic()
                    if now - last_print >= 1.0 or sent == total:
                        elapsed = max(now - start, 1e-6)
                        rate = (sent - offset) / elapsed / (1024 * 1024)
                        pct = (sent / total) * 100.0 if total else 100.0
                        eta = ((total - sent) / ((sent - offset) / elapsed)) if sent > offset else 0.0
                        print(
                            f"\r  {local_path.name}: {pct:5.1f}%  {sent/(1024*1024):.1f}/{total/(1024*1024):.1f} MiB  "
                            f"{rate:.2f} MiB/s  ETA {eta:.0f}s   ",
                            end="",
                            flush=True,
                        )
                        last_print = now
            proc.stdin.close()
        finally:
            if proc.stdin and not proc.stdin.closed:
                proc.stdin.close()
        print()
        rc = proc.wait()
        if rc != 0:
            raise RuntimeError(f"Transfer failed with exit code {rc} (partial file kept for resume)")

    got_sha = remote_sha256(ssh_base, remote_path)
    if got_sha != expected_sha:
        raise RuntimeError(f"Remote SHA256 mismatch for {remote_path}: got {got_sha}, expected {expected_sha}")
    log("8/14", f"  Verified remote SHA256: {remote_path}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--preflight", action="store_true", help="Read-only inspection and verification (default)")
    mode.add_argument("--install", action="store_true", help="Perform installation into internal LUKS2 backing FS")
    parser.add_argument("--artifacts", type=pathlib.Path, required=False, help="Directory with N3 CI artifacts + SHA256SUMS")
    parser.add_argument("--interface", help="USB network interface (e.g. en7 on macOS)")
    parser.add_argument("--host", help="Tablet SSH host or scoped IPv6 address (or set GTA3_CONSOLE_ADDR)")
    parser.add_argument("--user", default="root", help="SSH user on running Alpine tablet (default: root)")
    parser.add_argument("--ssh-key", type=pathlib.Path, default=DEFAULT_KEY, help="SSH private key path")
    parser.add_argument("--known-hosts", type=pathlib.Path, default=DEFAULT_KNOWN_HOSTS, help="SSH known_hosts path")
    parser.add_argument("--admin-pubkey", type=pathlib.Path, help="Public SSH key to stage for Duranium admin provisioning")
    parser.add_argument("--image-size-gib", type=float, default=16.0, help="Expanded N3 ext4 image size in GiB (default: 16)")
    parser.add_argument("--yes-i-understand-internal-ufs", action="store_true", help="Skip interactive confirmation prompt")
    args = parser.parse_args()

    do_install = bool(args.install)
    tools = check_host_dependencies()

    # Stage 2: USB discovery
    iface = discover_usb_interface(args.interface)
    log("2/14", f"USB interface: {iface or '(not auto-detected; using explicit host/env)'}")
    host = discover_target_host(args.host, iface)
    log("2/14", f"Target SSH endpoint: {args.user}@{host}")

    # Stage 3: Verify tablet identity and SSH connectivity
    ssh_base = build_ssh_base(host, args.user, args.ssh_key.expanduser(), args.known_hosts.expanduser())
    log("3/14", "Verifying tablet identity and SSH connectivity...")
    id_res = ssh_run(
        ssh_base,
        "set -e; uname -a; tr '\\0' '\\n' < /proc/device-tree/model 2>/dev/null || true; id",
    )
    print(id_res.stdout.strip())
    if "gtactive3" not in id_res.stdout.lower() and "active3" not in id_res.stdout.lower() and "exynos9810" not in id_res.stdout.lower():
        log("3/14", "WARNING: model string did not contain gtactive3/active3/exynos9810; verify target carefully!")

    # Stage 4: Read-only storage & bootloader diagnostics
    log("4/14", "Collecting read-only storage and bootloader diagnostics...")
    diag_cmd = r"""
set -e
echo "=== LSBLK ==="
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,PARTLABEL,MOUNTPOINTS 2>/dev/null || lsblk
echo "=== LOSETUP ==="
losetup -a 2>/dev/null || true
echo "=== DF ROOT / BOOT ==="
df -h / /boot
echo "=== LOADER.CONF (read-only) ==="
cat /boot/loader/loader.conf 2>/dev/null || echo "(no /boot/loader/loader.conf)"
echo "=== EXISTING LOADER ENTRIES ==="
ls -la /boot/loader/entries/ 2>/dev/null || echo "(no /boot/loader/entries/)"
echo "=== REQUIRED TOOLS ON TABLET ==="
for t in zstd e2fsck resize2fs e2label blkid losetup debugfs sha256sum tar dd; do
  command -v "$t" >/dev/null && echo "  OK $t" || echo "  MISSING $t"
done
"""
    diag_res = ssh_run(ssh_base, diag_cmd)
    print(diag_res.stdout.strip())

    # Stage 5: Check available internal storage on /
    df_res = ssh_run(ssh_base, "df -Pk / | awk 'NR==2 {print $2, $3, $4}'")
    total_k, used_k, avail_k = map(int, df_res.stdout.split())
    avail_gib = avail_k / (1024 * 1024)
    log("5/14", f"Internal backing FS (/): total={total_k/(1024*1024):.2f} GiB used={used_k/(1024*1024):.2f} GiB free={avail_gib:.2f} GiB")

    min_needed_gib = args.image_size_gib + MIN_BACKING_FREE_GIB
    if avail_gib < min_needed_gib:
        msg = (
            f"Insufficient free space on backing FS: {avail_gib:.2f} GiB free, "
            f"need >= {min_needed_gib:.2f} GiB ({args.image_size_gib:.1f} GiB image + {MIN_BACKING_FREE_GIB:.1f} GiB safety margin)"
        )
        if do_install:
            raise RuntimeError(msg)
        log("5/14", f"WARNING: {msg}")
    else:
        log("5/14", f"OK free space check passed ({avail_gib:.2f} GiB >= {min_needed_gib:.2f} GiB)")

    # Stage 6: Verify local artifacts if supplied
    verified = None
    if args.artifacts:
        verified = verify_local_artifacts(args.artifacts.expanduser())
    elif do_install:
        raise RuntimeError("--artifacts <DIR> is required for --install")
    else:
        log("6/14", "No --artifacts directory supplied; skipping checksum verification in preflight.")

    if not do_install:
        log("PREFLIGHT", "Read-only preflight completed. No changes were made to the tablet.")
        print(
            "\nTo install after reviewing the diagnostics above, run:\n"
            f"  python3 {sys.argv[0]} --install --artifacts <DIR> --host {shlex.quote(host)} "
            f"--image-size-gib {args.image_size_gib:g}"
        )
        return 0

    assert verified is not None
    # Verify tablet has required Linux filesystem tools before touching disk.
    miss_res = ssh_run(
        ssh_base,
        "for t in zstd e2fsck resize2fs e2label debugfs sha256sum tar; do command -v $t >/dev/null || echo $t; done",
    )
    missing_tools = miss_res.stdout.split()
    if missing_tools:
        raise RuntimeError(f"Tablet is missing required tool(s): {', '.join(missing_tools)}")

    # Explicit operator confirmation before any write to internal storage.
    print("\n" + "=" * 72)
    print("CONFIRM DURANIUM N3 INTERNAL UFS INSTALLATION")
    print(f"  Target host:        {args.user}@{host}")
    print(f"  Image destination:  {DEFAULT_REMOTE_IMG} (target size: {args.image_size_gib:g} GiB)")
    print(f"  EFI entry:          /boot/loader/entries/{ENTRY_NAME}.conf (additive; Alpine remains default)")
    print("  Physical GPT:       /dev/sda and /dev/sda31 are NOT modified")
    print("  Auto-reboot:        DISABLED")
    print("=" * 72)
    if not args.yes_i_understand_internal_ufs:
        typed = input(f"Type '{CONFIRM_TOKEN}' to continue: ").strip()
        if typed != CONFIRM_TOKEN:
            raise RuntimeError("Confirmation token mismatch; aborting without changes.")

    # Stage 7: Provision admin SSH public key staging info (never embeds private keys!)
    admin_pubkey_text = None
    if args.admin_pubkey:
        pk = args.admin_pubkey.expanduser()
        if not pk.is_file():
            raise RuntimeError(f"Admin public key file not found: {pk}")
        admin_pubkey_text = pk.read_text().strip()
        if "PRIVATE KEY" in admin_pubkey_text:
            raise RuntimeError("Refusing to accept a PRIVATE key for --admin-pubkey!")
        log("7/14", f"Prepared admin SSH public key from {pk}")
    else:
        log("7/14", "No --admin-pubkey supplied; admin SSH key can be added after first boot or via Nix config.")

    # Stage 8: Transfer compressed artifacts directly into backing FS staging dir
    rootfs_path, rootfs_sha, _ = verified[ROOTFS_NAME]
    efi_path, efi_sha, _ = verified[EFI_TAR_NAME]
    remote_rootfs_zst = f"{DEFAULT_REMOTE_STAGING}/{ROOTFS_NAME}"
    remote_efi_zst = f"{DEFAULT_REMOTE_STAGING}/{EFI_TAR_NAME}"
    has_rsync = bool(tools["rsync"])
    transfer_file_resumable(ssh_base, rootfs_path, remote_rootfs_zst, rootfs_sha, has_rsync)
    transfer_file_resumable(ssh_base, efi_path, remote_efi_zst, efi_sha, has_rsync)

    # Stage 9 & 10: Decompress directly to final image path, check, and expand to target GiB
    target_mib = int(round(args.image_size_gib * 1024))
    log("9/14", f"Preparing internal NixOS filesystem at {DEFAULT_REMOTE_IMG}...")
    log("10/14", f"Decompressing {ROOTFS_NAME} directly (no extra uncompressed copy) and expanding to {target_mib} MiB...")
    prep_script = f"""
set -eu
mkdir -p {shlex.quote(DEFAULT_REMOTE_DIR)}
zstd -d -f -T0 {shlex.quote(remote_rootfs_zst)} -o {shlex.quote(DEFAULT_REMOTE_IMG)}
rm -f {shlex.quote(remote_rootfs_zst)}
e2fsck -fn {shlex.quote(DEFAULT_REMOTE_IMG)}
cur_bytes="$(stat -c %s {shlex.quote(DEFAULT_REMOTE_IMG)})"
cur_mib=$((cur_bytes / 1048576))
echo "Initial image size: ${{cur_mib}} MiB"
if [ "{target_mib}" -gt "$cur_mib" ]; then
  truncate -s "{target_mib}M" {shlex.quote(DEFAULT_REMOTE_IMG)}
  e2fsck -f -p {shlex.quote(DEFAULT_REMOTE_IMG)}
  resize2fs {shlex.quote(DEFAULT_REMOTE_IMG)}
fi
e2label {shlex.quote(DEFAULT_REMOTE_IMG)}
"""
    prep_res = ssh_run(ssh_base, prep_script, capture=False)
    if prep_res.returncode != 0:
        raise RuntimeError("Failed preparing/expanding ext4 image on tablet")

    # Stage 11: Install additive EFI boot bundle (NEVER overwrite loader.conf or Alpine!)
    log("11/14", "Installing additive EFI boot entry (leaving Alpine default untouched)...")
    efi_script = f"""
set -eu
tmp_efi="$(mktemp -d)"
trap 'rm -rf "$tmp_efi"' EXIT
zstd -d -c {shlex.quote(remote_efi_zst)} | tar -C "$tmp_efi" -xf -
rm -f {shlex.quote(remote_efi_zst)}
mkdir -p /boot/EFI/duranium-nixos/{ENTRY_NAME} /boot/loader/entries
cp -f "$tmp_efi/EFI/duranium-nixos/{ENTRY_NAME}/"* /boot/EFI/duranium-nixos/{ENTRY_NAME}/
cp -f "$tmp_efi/loader/entries/{ENTRY_NAME}.conf" /boot/loader/entries/{ENTRY_NAME}.conf
sync
ls -la /boot/EFI/duranium-nixos/{ENTRY_NAME}/ /boot/loader/entries/{ENTRY_NAME}.conf
echo "=== loader.conf (unchanged) ==="
cat /boot/loader/loader.conf 2>/dev/null || true
"""
    ssh_run(ssh_base, efi_script, capture=False)

    # Optionally inject public SSH key into /var/lib/duranium inside image (root 0:0)
    if admin_pubkey_text:
        log("7/14", "Staging admin authorized_keys into image (no private key)...")
        q_key = shlex.quote(admin_pubkey_text + "\n")
        ssh_run(
            ssh_base,
            f"""set -eu
mnt="$(mktemp -d)"
trap 'umount "$mnt" 2>/dev/null || true; rmdir "$mnt" 2>/dev/null || true' EXIT
mount -o loop,rw {shlex.quote(DEFAULT_REMOTE_IMG)} "$mnt"
mkdir -p "$mnt/var/lib/duranium" "$mnt/root/.ssh"
printf %s {q_key} > "$mnt/var/lib/duranium/admin_authorized_keys"
chmod 0644 "$mnt/var/lib/duranium/admin_authorized_keys"
chown 0:0 "$mnt/var/lib/duranium/admin_authorized_keys"
sync
""",
            capture=False,
        )

    # Stage 12: Verify installed files, ownership, permissions, and fsck
    log("12/14", "Verifying installed image integrity and UID/GID 0:0 ownership...")
    verify_script = f"""
set -eu
e2fsck -fn {shlex.quote(DEFAULT_REMOTE_IMG)}
debugfs -R "stat /" {shlex.quote(DEFAULT_REMOTE_IMG)} | grep -E 'Mode:|User:|Group:'
debugfs -R "stat /tmp" {shlex.quote(DEFAULT_REMOTE_IMG)} | grep -E 'Mode:|User:|Group:'
debugfs -R "stat /nix/store" {shlex.quote(DEFAULT_REMOTE_IMG)} | grep -E 'Mode:|User:|Group:'
debugfs -R "stat /nix-path-registration" {shlex.quote(DEFAULT_REMOTE_IMG)} | grep -E 'Mode:|User:|Group:'
ls -lh {shlex.quote(DEFAULT_REMOTE_IMG)}
df -h / /boot
"""
    ssh_run(ssh_base, verify_script, capture=False)

    # Stage 13 & 14: Print first-boot & recovery instructions (NO auto-reboot!)
    log("13/14", "First NixOS N3 boot entry is staged. Alpine remains the default boot entry.")
    log("14/14", "Deployment complete. Tablet was NOT rebooted automatically.")
    print(
        f"""
========================================================================
NEXT STEPS (OPERATOR-INITIATED — NO AUTOMATIC REBOOT)
========================================================================
1. Reboot the tablet when ready (from Alpine SSH: `sudo reboot`).
2. At the systemd-boot menu, select:
     Duranium NixOS N3 (SM-T575 Internal UFS)
   (Alpine stays the default entry if you do not select N3.)
3. Enter your existing LUKS2 passphrase when prompted by the N3 initrd.
4. Early-boot breadcrumbs are appended to:
     /duranium-nixos/boot-trace.log   (inside loop0p6 backing FS)
5. ROLLBACK (if N3 fails to boot):
   - Simply reboot: Alpine boots automatically by default.
   - To remove N3 cleanly from Alpine:
       rm -f /boot/loader/entries/{ENTRY_NAME}.conf
       rm -rf /boot/EFI/duranium-nixos/{ENTRY_NAME} {DEFAULT_REMOTE_IMG}
========================================================================
"""
    )
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
        sys.exit(f"ERROR: {exc}")
