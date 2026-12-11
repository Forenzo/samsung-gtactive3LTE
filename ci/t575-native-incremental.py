#!/usr/bin/env python3
"""Adapt only the disposable CI copy of the APKBUILD; retain upstream packaging."""
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text()
def replace(old, new):
    global s
    assert s.count(old) == 1, f'Unexpected APKBUILD: {old[:100]}'
    s = s.replace(old, new, 1)
replace('makedepends="\n', 'makedepends="\n\trsync\n\tccache\n')
start = s.index('build() {\n')
end = s.index('\npackage() {', start)
s = s[:start] + r"""_t575_make() {
    export CCACHE_DIR=/t575-kbuild/ccache
    export CCACHE_MAXSIZE=1G
    export CCACHE_COMPILERCHECK=content
    make -C /t575-kbuild/src O=/t575-kbuild/obj ARCH="$_carch" \
        CC="ccache gcc" HOSTCC=gcc \
        KBUILD_BUILD_VERSION="$((pkgrel + 1))-postmarketOS" "$@"
}

build() {
    unset LDFLAGS CROSS_COMPILE
    test "$(uname -m)" = aarch64 || return 1
    test -d /t575-kbuild || return 1
    mkdir -p /t575-kbuild/src /t575-kbuild/obj /t575-kbuild/ccache
    # Do not reuse objects after a compiler/binutils or build-tool change.
    (
        set -e
        gcc -v 2>&1
        ld --version
        as --version
        pahole --version
        make --version
        sha256sum "$(command -v gcc)" "$(gcc -print-prog-name=cc1)" \
            "$(command -v ld)" "$(command -v as)" "$(command -v pahole)"
        apk info -v | grep -v '^\.' | sort
    ) > /t575-kbuild/toolchain.new || return 1
    if ! cmp -s /t575-kbuild/toolchain.new /t575-kbuild/toolchain; then
        echo 'Cold Kbuild workspace: toolchain fingerprint changed or absent'
        rm -rf /t575-kbuild/obj
        mkdir -p /t575-kbuild/obj
        mv /t575-kbuild/toolchain.new /t575-kbuild/toolchain
    else
        rm /t575-kbuild/toolchain.new
        echo 'Warm Kbuild workspace: verified matching build environment'
    fi
    # No -t: freshly extracted/patch-touched files with identical bytes
    # must NOT acquire new mtimes in the persistent Kbuild source tree.
    rsync -rlp --checksum --delete --exclude=/.git --exclude=/.config \
        "$builddir/" /t575-kbuild/src/ || return 1
    sha256sum "$builddir/.config" | awk '{print $1}' > /t575-kbuild/config.new
    if ! cmp -s /t575-kbuild/config.new /t575-kbuild/obj/.t575-config-input || \
       ! test -s /t575-kbuild/obj/.config; then
        cp "$builddir/.config" /t575-kbuild/obj/.config
        mv /t575-kbuild/config.new /t575-kbuild/obj/.t575-config-input
    else
        rm /t575-kbuild/config.new
    fi
    export CCACHE_DIR=/t575-kbuild/ccache
    ccache -z
    echo '=== Native incremental kernel compilation ==='
    uname -m
    gcc -dumpmachine
    _t575_make -j"${T575_JOBS:-4}" || return 1
    ccache -s
    test -s /t575-kbuild/obj/arch/arm64/boot/Image || return 1
    test -s /t575-kbuild/obj/drivers/soc/samsung/exynos-pmu.o || return 1
    echo 'PASS: native kernel and PMU object present'
}
""" + s[end:]
replace('make install modules_install \\\n\t\tARCH="$_carch" \\\n\t\tCC="${CC:-gcc}" \\', '_t575_make install modules_install \\')
# All generated outputs now live in O=, not in the unpacked source tree.
for old in ('"$builddir"/include/config/kernel.release', '"$builddir"/.config', '"$builddir"/arch/$_carch/boot/dts/exynos/'):
    assert old in s, old
    s = s.replace(old, old.replace('"$builddir"', '/t575-kbuild/obj'))
p.write_text(s)
print('PASS: disposable APK recipe now uses native persistent Kbuild')
