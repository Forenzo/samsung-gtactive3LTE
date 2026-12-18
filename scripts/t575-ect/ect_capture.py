#!/usr/bin/env python3
"""SM-T575 ECT capture experiment, using the existing Mac/Docker research setup.

This never flashes, reboots, writes /dev/mem, or modifies a checked-out tree.
The 'dump' subcommand is also usable on the tablet with Python 3.
"""
import argparse
import hashlib
import mmap
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

BASE = 'df48f2fa72d6455d50dc41bca42812dc23ba242f'
PARTITION_SIZE = 61865984
LOG_BASE = 0x8ff100000
LOG_SIZE = 0x100000
ECT_OFFSET = 0xcd000
ECT_SIZE = 0x32000
HANDOFF_OFFSET = 0xff000
META_OFFSET = HANDOFF_OFFSET + 0x100
ECT_SOURCE = 0xa0000000
ECT_MAGIC = 0x31544345  # ECT1
PARA_MAGIC = 0x41524150
HASHES = {
    'original/boot-working.img': '6de101cc79be8fbab82bec458f437ec03bc5162362bc56e21df3feafff8330cd',
    'output/boot-ect-signature-verified.img': '2095adac314529ff5efe66048312c0cc928f7c0439ec104c069f62a0c1a85419',
    'output/Image': 'e4392c96b1734be3722bc1cb662497c7032d764ba12fbd63434686840ae3a6ff',
    'output/dtb': '718e57c1e22390d98159ab0edf94c04c50036f02c707c2fcfbf93dca39478462',
    'output/ramdisk': 'cfac88582d75a2d3e985dd1e46613be2f62cf36da39a25482d8e7a3c7f064cae',
    'output/u-boot.bin': '3072f5925d71fa7504cb79957756b83c30566ddf3ef421d545b8ed63181e5255',
}
UL_FILE = 'bootchain/uniLoader/main/chainload.c'
UB_FILE = 'bootchain/u-boot/board/samsung/exynos-mobile/exynos-mobile.c'

# Enabled ONLY in the isolated copy of the exact original uniLoader, built
# with gtactive3lte_chain_defconfig. The original source address and size are
# from the owner's stock FDT and the PARA signature was observed on hardware.
CAPTURE_C = r'''
#ifdef CONFIG_SAMSUNG_GTACTIVE3LTE
#define ECT_SRC         0xa0000000UL
#define ECT_BYTES       0x32000UL
#define ECT_DST         0x8ff1cd000UL
#define ECT_META        0x8ff1ff100UL
#define ECT_CAPTURE_MAGIC 0x31544345U /* ECT1 */
#define ECT_PARA_MAGIC    0x41524150U /* PARA */
#if CONFIG_CHAINLOAD_ENTRY != 0xa0000000 || CONFIG_CHAINLOAD_HANDOFF_ADDR != 0x8ff1ff000
#error ECT capture is only for the verified SM-T575 chain layout
#endif

/* Invalidate even on an early fallback, so warm resets cannot return a
 * previous run's capture as current. Keep the existing 128-byte ABI intact. */
static void ect_capture_invalidate(void)
{
	volatile uint32_t *meta = (volatile uint32_t *)ECT_META;
	meta[0] = 0;
	dcache_clean_range(ECT_META, 64);
}

static void ect_capture(struct chain_info *ci, void *fdt)
{
	const fdt32_t *p;
	volatile uint32_t *meta = (volatile uint32_t *)ECT_META;
	const unsigned char *data = (const unsigned char *)ECT_DST;
	uint32_t hash = 2166136261U;
	unsigned long i;
	int node, len;

	/* If the passed stock FDT describes ECT, require the exact verified
	 * address and size. Some previous FDTs omit this node; the dedicated
	 * LTE build still uses the fixed, hardware-confirmed address. */
	node = fdt_path_offset(fdt, "/ect");
	if (node >= 0) {
		p = fdt_getprop(fdt, node, "parameter_address", &len);
		if (!p || len != 4 || fdt32_to_cpu(*p) != ECT_SRC)
			return;
		p = fdt_getprop(fdt, node, "parameter_size", &len);
		if (!p || len != 4 || fdt32_to_cpu(*p) != ECT_BYTES)
			return;
	} else if (node != -FDT_ERR_NOTFOUND) {
		return;
	}

	ci->reserved = *(volatile uint32_t *)ECT_SRC;
	if (ci->reserved != ECT_PARA_MAGIC)
		return;

	/* Source and destination are disjoint, aligned, and in the verified
	 * RAM layout. Preserve before U-Boot overwrites the source. */
	memcpy((void *)ECT_DST, (const void *)ECT_SRC, ECT_BYTES);
	for (i = 0; i < ECT_BYTES; i++)
		hash = (hash ^ data[i]) * 16777619U;
	dcache_clean_range(ECT_DST, ECT_BYTES);
	meta[1] = 1;                 /* format version */
	meta[2] = ci->boot_count;
	meta[3] = ECT_BYTES;
	meta[4] = hash;              /* FNV-1a, integrity not authentication */
	meta[5] = ECT_SRC;
	meta[6] = ci->reserved;
	meta[7] = 0;
	dcache_clean_range(ECT_META, 64);
	meta[0] = ECT_CAPTURE_MAGIC; /* publish only after data is coherent */
	dcache_clean_range(ECT_META, 64);
}
#endif
'''


def require(condition, message):
    if not condition:
        raise ValueError(message)


def run(*args, **kwargs):
    print('+', ' '.join(map(str, args)), flush=True)
    return subprocess.run([str(x) for x in args], check=True, **kwargs)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def git_blob(data):
    return hashlib.sha1(f'blob {len(data)}\0'.encode() + data).hexdigest()


def replace_once(text, old, new):
    require(text.count(old) == 1, f'Source anchor missing or ambiguous: {old[:80]}')
    return text.replace(old, new, 1)


def patch_sources(root):
    ul = root / UL_FILE
    ub = root / UB_FILE
    require(git_blob(ul.read_bytes()) == '4c7db2040182313d19a5ff5cfb8ab5950148df40', 'Unexpected uniLoader source')
    require(git_blob(ub.read_bytes()) == '78520e4ac5b971d353529da4a52f0c55150101dc', 'Unexpected U-Boot source')
    s = ul.read_text()
    s = replace_once(s, '/* Find "key=" in a kernel command line;', CAPTURE_C + '\n/* Find "key=" in a kernel command line;')
    s = replace_once(s, '\tmemset(&ci, 0, sizeof(ci));', '\tmemset(&ci, 0, sizeof(ci));\n#ifdef CONFIG_SAMSUNG_GTACTIVE3LTE\n\tect_capture_invalidate();\n#endif')
    s = replace_once(s, '\tfdt_len = (fdt_totalsize(fdt_src) + 15) & ~15UL;', '#ifdef CONFIG_SAMSUNG_GTACTIVE3LTE\n\tect_capture(&ci, fdt_src);\n#endif\n\tfdt_len = (fdt_totalsize(fdt_src) + 15) & ~15UL;')
    ul.write_text(s)
    s = ub.read_text()
    s = replace_once(s, '#define RAMLOG_SIZE\t0xff000', '#define RAMLOG_SIZE\t0xff000 /* fixed handoff offset */\n#define RAMLOG_CAPACITY\t0xcd000 /* tail reserved for SM-T575 ECT */')
    s = replace_once(s, 'if (len >= RAMLOG_SIZE - 8)', 'if (len >= RAMLOG_CAPACITY - 8)')
    require(s.count('CONFIG_EXYNOS_MOBILE_RAMLOG_ADDR + RAMLOG_SIZE') == 2, 'Handoff addressing changed')
    ub.write_text(s)


def align(n, page):
    return (n + page - 1) // page * page


def android_parts(b):
    require(b[:8] == b'ANDROID!', 'Not an Android boot image')
    u32 = lambda off: struct.unpack_from('<I', b, off)[0]
    page = u32(36)
    require(page == 2048 and u32(40) == 2 and u32(1644) == 1660, 'Unexpected boot header layout')
    sizes = [u32(i) for i in (8, 16, 24, 1632, 1648)]
    names = ('kernel', 'ramdisk', 'second', 'recovery_dtbo', 'dtb')
    parts = {}
    cursor = page
    h = hashlib.sha1()
    for name, size in zip(names, sizes):
        if name == 'recovery_dtbo' and size:
            require(struct.unpack_from('<Q', b, 1636)[0] == cursor, 'Unexpected recovery DTBO offset')
        require(cursor + size <= len(b), f'Truncated {name}')
        part = b[cursor:cursor + size]
        parts[name] = part
        h.update(part)
        h.update(struct.pack('<I', size))
        cursor += align(size, page)
    return page, parts, h.digest()


def repack(original, loader):
    require(len(original) == PARTITION_SIZE and original[-64:-60] == b'AVBf', 'Unexpected original partition/footer')
    original_size = struct.unpack_from('>Q', original, len(original) - 52)[0]
    require(2048 < original_size < len(original) - 64, 'Invalid AVB original size')
    original = original[:original_size]
    page, parts, digest = android_parts(original)
    require(original[576:596] == digest, 'Original Android header SHA1 invalid')
    require(loader[0x38:0x3c] == b'ARM\x64', 'New uniLoader has no ARM64 Image header')
    old_span = align(len(parts['kernel']), page)
    new_span = align(len(loader), page)
    new = bytearray(original[:page] + loader.ljust(new_span, b'\0') + original[page + old_span:])
    struct.pack_into('<I', new, 8, len(loader))
    if parts['recovery_dtbo']:
        old_offset = struct.unpack_from('<Q', original, 1636)[0]
        struct.pack_into('<Q', new, 1636, old_offset + new_span - old_span)
    _, updated, digest = android_parts(new)
    struct.pack_into('20s', new, 576, digest)
    require(updated['kernel'] == loader, 'Repacked loader mismatch')
    for name in ('ramdisk', 'second', 'recovery_dtbo', 'dtb'):
        require(parts[name] == updated[name], f'{name} changed')
    require(len(new) < PARTITION_SIZE - 65536, 'Boot partition capacity exceeded')
    return bytes(new)


def check_payloads(loader, paths):
    require(loader[0x38:0x3c] == b'ARM\x64', 'Invalid ARM64 uniLoader')
    # The linker places each named blob at a 4096-byte alignment. Exact
    # byte equality includes the complete original fallback kernel/ramdisk/DTB.
    cursor = 0
    for path in paths:
        b = path.read_bytes()
        require(bool(b), f'Empty payload {path.name}')
        pos = loader.find(b, cursor)
        require(pos >= 0 and pos % 4096 == 0, f'Payload absent or misaligned: {path.name}')
        print(f'{path.name}: identical at {pos:#x}, sha256 {sha(b)}')
        cursor = pos + len(b)


def build(args):
    repo = args.repo.expanduser().resolve()
    work = args.work.expanduser().resolve()
    output = work / 'output/ect-full'
    require(not output.exists(), f'Output already exists: {output}; preserve it or rename it before rebuilding')
    for name, expected in HASHES.items():
        require(sha((work / name).read_bytes()) == expected, f'Hash mismatch: {name}')
    # Independently confirm the extracted original blobs are actually present
    # in the saved working loader, rather than only trusting individual hashes.
    _, original_parts, original_digest = android_parts((work/'original/boot-working.img').read_bytes())
    require((work/'original/boot-working.img').read_bytes()[576:596] == original_digest, 'Original boot header checksum mismatch')
    check_payloads(original_parts['kernel'], [work/'output'/n for n in ('Image','dtb','ramdisk','u-boot.bin')])
    key = work / 'output/ect-test-key.pem'
    avb = args.avb.expanduser().resolve()
    require(key.is_file() and avb.is_file(), 'Existing local AVB key or avbtool missing')
    run('git', '-C', repo, 'cat-file', '-e', BASE + '^{commit}')
    tree = subprocess.check_output(['git', '-C', str(repo), 'rev-parse', BASE + ':bootchain/u-boot'], text=True).strip()
    require(tree == 'a656b737affb6ff61159a86f86a4d69a6e2347a1', 'Original U-Boot source tree mismatch')
    root = Path(tempfile.mkdtemp(prefix='ect-full-build-', dir=work))
    container_root = '/work/' + root.name
    try:
        (root / 'mount-check').write_text(root.name)
        observed = subprocess.check_output(['docker','exec',args.container,'cat',container_root+'/mount-check'],text=True)
        require(observed == root.name, 'Existing Docker /work bind mount does not match the research directory')
        arch = subprocess.check_output(['docker','exec',args.container,'uname','-m'],text=True).strip()
        require(arch == 'aarch64', f'Expected native ARM64 Docker builder, got {arch}')
        print('Extracting the original source commit from local Git (no Linux download)', flush=True)
        with subprocess.Popen(['git','-C',str(repo),'archive',BASE,'bootchain/u-boot','bootchain/uniLoader'],stdout=subprocess.PIPE) as archive:
            try:
                run('tar','-x','-C',root,stdin=archive.stdout)
            finally:
                archive.stdout.close()
            require(archive.wait() == 0, 'git archive failed')
        patch_sources(root)
        ul = root / 'bootchain/uniLoader'
        (ul / 'blob').mkdir(exist_ok=True)
        for name in ('Image','dtb','ramdisk'):
            shutil.copyfile(work/'output'/name, ul/'blob'/name)
        # The existing container is reused; missing U-Boot host dependencies
        # are installed only if necessary, never upgrade existing packages.
        commands = r'''
set -euo pipefail
cd "$1"
jobs="$2"
packages=(make gcc binutils bc bison flex device-tree-compiler python3 python3-dev python3-setuptools python3-pyelftools python3-jsonschema python3-yaml swig libssl-dev libgnutls28-dev pkg-config uuid-dev)
missing=()
for p in "${packages[@]}"; do
  if [ "$(dpkg-query -W -f='${db:Status-Status}' "$p" 2>/dev/null || true)" != installed ]; then missing+=("$p"); fi
done
if [ "${#missing[@]}" -gt 0 ]; then
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${missing[@]}"
fi
command -v aarch64-linux-gnu-gcc
command -v aarch64-linux-gnu-objcopy
make -C bootchain/u-boot O="$PWD/u-boot-out" CROSS_COMPILE=aarch64-linux-gnu- gtactive3lte_defconfig
grep -qx 'CONFIG_DEFAULT_DEVICE_TREE="exynos/exynos9810-gtactive3"' u-boot-out/.config
grep -qx 'CONFIG_EXYNOS_MOBILE_RAMLOG=y' u-boot-out/.config
grep -qx 'CONFIG_EXYNOS_MOBILE_RAMLOG_ADDR=0x8ff100000' u-boot-out/.config
make -C bootchain/u-boot O="$PWD/u-boot-out" CROSS_COMPILE=aarch64-linux-gnu- -j"$jobs"
cp u-boot-out/u-boot.bin bootchain/uniLoader/blob/u-boot.bin
make -C bootchain/uniLoader ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- gtactive3lte_chain_defconfig
make -C bootchain/uniLoader ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j"$jobs"
grep -qx '#define CONFIG_SAMSUNG_GTACTIVE3LTE 1' bootchain/uniLoader/include/generated/autoconf.h
grep -qx '#define CONFIG_CHAINLOAD_DEFAULT 0' bootchain/uniLoader/include/generated/autoconf.h
'''
        # Keep a log outside the isolated build directory on both success and failure.
        logfile = work / ('output/' + root.name + '.log')
        with logfile.open('xb') as log:
            with subprocess.Popen(['docker','exec','-u','0',args.container,'bash','-c',commands,'build',container_root,str(args.jobs)],stdout=subprocess.PIPE,stderr=subprocess.STDOUT) as p:
                for line in p.stdout:
                    log.write(line)
                    print(line.decode(errors='replace'),end='',flush=True)
                require(p.wait() == 0, f'Build failed; see {logfile}')
        loader = (ul / 'uniLoader').read_bytes()
        uboot = ul / 'blob/u-boot.bin'
        require(uboot.read_bytes()[0x38:0x3c] == b'ARM\x64', 'New U-Boot is not an ARM64 Image')
        check_payloads(loader, [ul/'blob'/n for n in ('Image','dtb','ramdisk','u-boot.bin')])
        unsigned = repack((work/'original/boot-working.img').read_bytes(), loader)
        package = root / 'package'
        package.mkdir()
        image = package / 'boot.img'
        image.write_bytes(unsigned)
        run('python3',avb,'add_hash_footer','--image',image,'--partition_name','boot','--partition_size',str(PARTITION_SIZE),'--algorithm','SHA256_RSA4096','--key',key,'--rollback_index','0')
        run('python3',avb,'verify_image','--image',image,'--key',key)
        signed = image.read_bytes()
        require(len(signed) == PARTITION_SIZE and signed[:len(unsigned)] == unsigned, 'AVB changed boot payload or size')
        require(sha((work/'original/boot-working.img').read_bytes()) == HASHES['original/boot-working.img'], 'Original BOOT changed')
        require(sha((work/'output/boot-ect-signature-verified.img').read_bytes()) == HASHES['output/boot-ect-signature-verified.img'], 'Verified probe changed')
        (package/'SHA256SUMS').write_text(sha(signed)+'  boot.img\n')
        (package/'BUILD-INFO').write_text(f'Source commit: {BASE}\nU-Boot source tree: {tree}\nNew U-Boot SHA256: {sha(uboot.read_bytes())}\nNew uniLoader SHA256: {sha(loader)}\nOriginal Android ramdisk, second, recovery_dtbo and DTB identical.\nAVB verified with local experiment key (not Samsung trust).\nHardware test pending.\n')
        shutil.copyfile(Path(__file__),package/'ect_capture.py')
        require(not output.exists(), 'Output appeared during build; refusing to replace')
        package.rename(output)
    except BaseException:
        print(f'Build stopped. Isolated files preserved at {root}', flush=True)
        raise
    else:
        try:
            shutil.rmtree(root)
        except OSError as exc:
            print(f'Verified image published; temporary build cleanup failed: {exc}')
    print(f'\nREADY FOR MANUAL REVIEW: {output}/boot.img\nSHA256: {sha(signed)}\nNo partition has been flashed.')


def fnv1a(data):
    h = 2166136261
    for byte in data:
        h = ((h ^ byte) * 16777619) & 0xffffffff
    return h


def validate_snapshot(snapshot):
    require(len(snapshot) == LOG_SIZE, 'Reserved area size mismatch')
    w = struct.unpack_from('<32I', snapshot, HANDOFF_OFFSET)
    m = struct.unpack_from('<8I', snapshot, META_OFFSET)
    require(w[0] == 0x48434c55 and w[1] == 1 and w[3] == 0 and w[19] == 7, 'Not a successful chained OS handoff')
    require(m[0] == ECT_MAGIC and m[1] == 1 and m[2] == w[2], 'No valid current-boot ECT capture')
    require(m[3] == ECT_SIZE and m[5] == ECT_SOURCE and m[6] == w[23] == PARA_MAGIC and m[7] == 0, 'Unexpected capture metadata')
    data = snapshot[ECT_OFFSET:HANDOFF_OFFSET]
    require(data[:4] == b'PARA' and fnv1a(data) == m[4], 'Capture signature or checksum mismatch')
    return data, w[2]


def dump(path):
    # Read only the already-reserved diagnostic region; no /dev/mem writes.
    fd = os.open('/dev/mem', os.O_RDONLY | os.O_SYNC)
    try:
        with mmap.mmap(fd, LOG_SIZE, flags=mmap.MAP_SHARED, prot=mmap.PROT_READ, offset=LOG_BASE) as mm:
            snapshot = mm[:]
            require(mm[ECT_OFFSET:] == snapshot[ECT_OFFSET:], 'Capture changed while reading')
    finally:
        os.close(fd)
    data, boot_count = validate_snapshot(snapshot)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, 'wb') as f:
        f.write(data)
    print(f'ECT candidate: {len(data)} bytes; boot count {boot_count}; SHA256 {sha(data)}')
    print('Transport integrity verified. ECT directory/table semantics not yet validated.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='operation', required=True)
    b = sub.add_parser('build')
    b.add_argument('--repo', type=Path, default=Path.home()/'t575-upstream-sync')
    b.add_argument('--work', type=Path, default=Path.home()/'t575-power-research/r40-ect')
    b.add_argument('--container', default='t575-uniloader-builder')
    b.add_argument('--avb', type=Path, default=Path.home()/'.cache/gtactive3-t575/aosp-android-15.0.0_r1/avbtool.py')
    b.add_argument('--jobs', type=int, default=4)
    d = sub.add_parser('dump')
    d.add_argument('path', type=Path)
    args = parser.parse_args()
    if args.operation == 'build':
        require(1 <= args.jobs <= 16, 'Invalid build job count')
        build(args)
    else:
        dump(args.path)


if __name__ == '__main__':
    main()
