# SM-T575 r40 ECT capture (experimental, BOOT only)

The stock `/ect` node described `0xa0000000` (size `0x32000`). The ECT `PARA` signature was observed at uniLoader entry, but EFI later saw the U-Boot ARM64 Image at that address. The experiment captures only that range before chain relocation. It is not a memory DVFS driver, does not change clock/voltage requests, and does not require Android. The r39 installed kernel, r35 recovery and original BOOT remain unchanged.

The original reserved diagnostic MiB is divided as follows:

| Physical range (end exclusive) | Purpose |
| --- | --- |
| `0x8ff100000`–`0x8ff1cd000` | 820 KiB U-Boot RAM console, with length cap |
| `0x8ff1cd000`–`0x8ff1ff000` | 200 KiB ECT copy |
| `0x8ff1ff000`–`0x8ff200000` | Existing 4 KiB handoff record page; existing ABI unchanged, new 32-byte metadata at +0x100 |

The new metadata is invalidated on entry and published after the copy and data cache cleaning. Linux checks the successful stage-7 handoff, current boot count, exact size/address/signature and FNV-1a checksum. That verifies transport integrity only, not the ECT directory format or suitability of any frequency table for DVFS.

## Build on the Mac (no flash)

The script uses the original source commit and exact input hashes from the previous successful experiment. It requires the existing `t575-uniloader-builder` ARM64 Docker container with the research directory mounted at `/work`, the local checkout, extracted original payloads, pinned `avbtool.py`, and existing test key. It checks these before changing anything, pulls no Linux source, and installs missing U-Boot build dependencies only when required. It never writes to the original checkout or signs with a public/private key from GitHub.

```sh
cd ~/t575-upstream-sync
git fetch origin work/t575-power-r40-ect
git show FETCH_HEAD:scripts/t575-ect/ect_capture.py > /tmp/ect_capture.py
python3 /tmp/ect_capture.py build
```

A successful build outputs `~/t575-power-research/r40-ect/output/ect-full/boot.img`, `SHA256SUMS`, `BUILD-INFO`, and a copy of the extraction script. It checks both the original and the new embedded payloads, repacks the v2 Android header even if the kernel's page-aligned length changes, recalculates SHA1, checks the unchanged outer payloads and verifies AVB against the local experiment key. AVB verification is not a guarantee of S-Boot compatibility. No partition is flashed automatically. The original and the signature-verified experimental BOOT are both checked and retained. The isolated build files are removed on success; on failure the temporary directory and log are retained.

## Manual hardware verification (only after the build succeeds)

Confirm the tablet is an SM-T575 with the working BOOT backup available and enter Samsung Download mode using the established procedure. Review the build information and hash first; only flash BOOT, never the other partitions:

```sh
cd ~/t575-power-research/r40-ect/output/ect-full
shasum -a 256 -c SHA256SUMS
cat BUILD-INFO
# Run only after verifying the device/model and entering Download mode:
heimdall flash --BOOT boot.img --no-reboot
```

Manually cold boot after the flash. If it does not boot, restore the verified `original/boot-working.img` using the established BOOT-only recovery procedure. Do not modify the kernel, recovery, or other partitions.

After the tablet boots, reconnect USB Ethernet and run the following from the Mac (the script is transferred by SSH, not typed on the tablet):

```sh
cd ~/t575-power-research/r40-ect/output/ect-full
sudo ifconfig en7 inet 192.168.77.1 netmask 255.255.255.0 up
ssh Xnopish@192.168.77.2 'cat > /tmp/t575-ect-capture.py' < ect_capture.py
ssh -t Xnopish@192.168.77.2 'sudo python3 /tmp/t575-ect-capture.py dump /tmp/t575-ect-full.bin && sudo chown Xnopish /tmp/t575-ect-full.bin'
# Do not overwrite an existing dump; a failed connection leaves only .part.
( set -e; test ! -e ect-full.bin; umask 077; ssh Xnopish@192.168.77.2 'cat /tmp/t575-ect-full.bin' > ect-full.bin.part; test "$(wc -c < ect-full.bin.part | tr -d " ")" = 204800; mv ect-full.bin.part ect-full.bin; shasum -a 256 ect-full.bin )
```

Compare its SHA256 with the tablet's printed hash. Keep the dump local to the research directory. Before rerunning capture, remove or move the prior `/tmp/t575-ect-full.bin` on the tablet after successfully retrieving it; the extractor deliberately refuses to overwrite a file. Never publish raw firmware data or the local test key to GitHub. No MIF or INT change is enabled by this experiment. Parse the vendor ECT directory and DVFS/MINLOCK tables separately after a valid capture.

## Offline testing

`python3 scripts/t575-ect/test_ect_capture.py` exercises synthetic boot header reconstruction, alignment changes, payload retention, invalid/stale/corrupt capture rejection and memory-layout arithmetic. Source patch anchors were checked against the exact two source blobs. The C copy/checksum routine was also exercised in a host-side mock memory/FDT test; that is not equivalent to compiling and booting the real AArch64 boot chain.
