# SM-T575 r40 — Memory Bandwidth & Power Management Status

- **Branch:** `work/r40-antigravity-power`
- **Base:** `work/t575-power-r40-ect` (`53c28e24`)
- **Validation level:** Offline host unit tests + ARM64 cross-compilation only. **NO physical SM-T575 hardware validation has been performed.**
- **Default activation:** Every new kernel option, module parameter, and TuneD memory devfreq policy is **disabled by default**. `config-postmarketos-exynos9810.aarch64` is untouched to preserve the primary team's native ARM64 Kbuild cache key.

## Milestone Commits

| Commit | Area | Summary |
|---|---|---|
| `8d9e8415` | PPMU | `t575-r40-ppmu.patch`: Exynos 9810 support in upstream `exynos-ppmu`, shared pure calculation header `include/soc/samsung/exynos9810-ppmu-calc.h`, DT binding update |
| `8b72c1e5` | BTS / BW | `t575-r40-bts-bw.patch`: `exynos9810-bw` aggregator + header, optional raise-before/release-after voting in `exynos9810_dpu.c` and `panfrost_devfreq.c` |
| `a578df06` | Devfreq | `t575-r40-mem-devfreq.patch` + `configs/t575-r40-memory-pm.config`: standard `devfreq` (`simple_ondemand`) integration with backend contract |
| `b27e0bdb` | Runtime PM | `t575-r40-runtime-pm.patch`: opt-in runtime PM fixes for CSIS, A-Box idle clock gating, and UFS Hibern8 test toggle |
| `a12a9f4c` | TuneD | Preserved all 4 profiles (`powersave`, `balanced-battery`, `balanced`, `throughput-performance`), fixed `gtactive3wifi-input-boost.c` external `min==max` pin clobber + added `SIGUSR1` cap refresh & numeric validation, added commented memory devfreq placeholders |
| `dbe99659` | Packaging | Registered r40 patches in `linux-postmarketos-exynos9810/APKBUILD` (`pkgrel=40`) with verified SHA-512 checksums; Kbuild cache key unchanged |
| `1701a888` | Tests | `tests/r40-memory-pm/` self-contained host unit tests extracting headers directly from tracked patches + default-off parameter checks |

## 1. Exynos 9810 PPMU Support & Provenance

Reference source inspected: `LineageOS/android_kernel_samsung_exynos9810` (`lineage-20`):
- `drivers/devfreq/exynos/exynos_ppmu.c`
- `drivers/devfreq/exynos/exynos_ppmu.h`
- `drivers/soc/samsung/cal-if/exynos9810/cmucal-qch.c` & `cmucal-sfr.c`
- `include/soc/samsung/bts.h` (`BUS_WIDTH = 16`)
- `arch/arm64/boot/dts/exynos/exynos9810-starlte_eur_open_16.dts`

### Confirmed register differences vs upstream `exynos-ppmu` (PPMUv2.0)

| Register / Bit | Upstream `PPMU_V2_*` | Exynos 9810 `exynos_ppmu.c` | Action |
|---|---|---|---|
| `PMNC` | `0x04` | `0x04` (`BIT(24)` Q-ch disable + `BIT(20)` AUTO mode) | Added `PPMU_V2_PMNC_QCH_DIS_MASK` and `samsung,ppmu-qch-disable` |
| `CNTENS/ENC/INTENS/ENC/FLAG/CNT_AUTO` | `0x08..0x30` | Matches | Reused upstream definitions |
| `PMCNT{0..2}_HIGH` | missing | `0x4c`, `0x50`, `0x54` | Added 40-bit extended high words |
| `CCNT_HIGH` | missing | `0x58` | Added 40-bit cycle counter high word |
| `PMCNT3_LOW/HIGH`, `CCNT_LOW` | `0x40`, `0x44`, `0x48` | Matches | Added tear-free hi-lo-hi snapshot reads |
| Default event types | `0x4 \| 0x5 = 0x5` (bug: write-only!) | `RD_ACT=0x0`, `WR_ACT=0x1`, `RD_DATA=0x4`, `WR_DATA=0x5`, `EVT3_RW_DATA=0x22` | Fixed for `samsung,exynos9810-ppmu` via `exynos9810_ppmu_default_event_type()` |
| `CNTENC` read error | `return 0;` (swallowed) | — | Fixed to propagate `return ret;` |
| `regmap_config` | single mutable global struct | — | Changed to per-device stack copy |
| Clock / suspend-resume | `devm_clk_get`, no PM ops | Q-channel controls in `cmucal-qch.c` | Switched to `devm_clk_get_optional()` + `DEFINE_SIMPLE_DEV_PM_OPS` |

### Blocker: PPMU physical MMIO base addresses
**No Exynos 9810 PPMU MMIO base addresses are published in the LineageOS Exynos 9810 kernel or `starlte_16.dts`.** Samsung shipped `use_get_dev = "false"` (`polling_ms = 0`, PM-QoS `interactive` governor) and used firmware-side `bcm_setup=`.

Per strict provenance rules, **no PPMU DT nodes or fabricated addresses were added**. Adding DT nodes requires TRM/hardware verification of the exact physical base addresses and beat-to-byte multiplier.

## 2. BTS, Display Bandwidth Protection & TREX Analysis

Reference source inspected: `bts-exynos9810.c`, `cal_bts9810.c`, `cal_bts9810.h`, `dpu_9810/bts.c`, `exynos9810_bus_mif.c`, `exynos9810_bus_int.c`.

### SM-T575 1200×1920@60 calculation
Using Samsung's `dpu_9810/bts.c` and `bts_bw_calc()` formulas:
- Resolution clock (`1200 × 1920 × 63 × 1.1 / 1000 + 1`): **159,668 kHz**
- Single XRGB8888 (32 bpp) full-screen layer: **~728,087 KB/s** (~728 MB/s, raw 553 MB/s)
- Minimum MIF (`total_bw × 100 / (16 × 65)`): **~70 MHz** (well below the 421 MHz factory floor)
- Minimum INT (`int_bw × 100 / (16 × 70)`): **~65 MHz** (well below the 107 MHz factory floor)
- **4K DisplayPort overrides (`UHD_60HZ_PIXEL_CLOCK`: MIF 1794 / INT 534 / DISP 400 MHz) are excluded** — they do not apply to the tablet's internal 1200×1920@60 DSI panel.
- Conservative active-display safety floor defaults to **421 MHz MIF / 107 MHz INT** (recovered factory ECT minimums).

### TREX QoS registers
Proven TREX/SCI/SMC physical addresses and register offsets are documented in `include/soc/samsung/exynos9810-bw.h`. **Direct TREX MMIO writes are disabled by default** (`enable_trex_qos=0`) because the bootloader already initializes QoS and hardware testing is required before modifying `TREX_RCON`/`TREX_WCON`/`QMAX_THRESHOLD_*`/`SCI_CRPCONTROL*`.

### Voting ordering
- `exynos9810_bw_vote_prepare()` applies only upward increases (called **before** `e9810_panel_unblank()` in DPU and **before** `dev_pm_opp_set_rate()` in Panfrost).
- `exynos9810_bw_vote_commit()` / `exynos9810_bw_vote_release()` applies decreases/releases (called **after** `e9810_panel_blank()` in DPU, after OPP switch in Panfrost, and on GPU runtime suspend).

## 3. Proposed Backend Interface (for Primary Team's ACPM/FVMAP Driver)

Defined in `include/soc/samsung/exynos9810-mem-devfreq.h`:

```c
struct exynos9810_mem_backend {
    const char *name;
    void *priv;
    int (*set_freq_khz)(void *priv, u32 mif_khz, u32 int_khz);
    u32 (*get_freq_khz)(void *priv, enum exynos9810_mem_domain domain);
    int (*get_limits_khz)(void *priv, u32 *mif_min, u32 *mif_max,
                          u32 *int_min, u32 *int_max);
};

int  exynos9810_mem_register_backend(const struct exynos9810_mem_backend *backend);
void exynos9810_mem_unregister_backend(const struct exynos9810_mem_backend *backend);
int  exynos9810_mem_set_thermal_max_khz(u32 max_mif_khz);
```

Contract guarantees:
- **Zero means unknown:** `get_freq_khz()` returning `0` (or `NULL` callback) causes `measured_freq_khz` sysfs and `devfreq_dev_status.current_frequency` to report `0`. Cached `requested_freq_khz` is exposed in a separate sysfs attribute and **never** substituted as a measured frequency.
- **No speculative ACPM calls:** `exynos9810-mem-devfreq` starts in observe-only mode (`enable_scaling=0`). No hardware request is emitted unless both `enable_scaling=1` AND a backend is registered.
- **Dependency pairing:** Uses the recovered factory ECT MIF→INT minimum pairs (`1794→400`, `1539→336`, `1352→336`, `≤1014→107` kHz) to compute `target_int_khz` passed alongside `target_mif_khz`; the primary team's backend remains authoritative for active FVMAP limits and hardware dependency enforcement.
- **Constraint precedence:** `thermal_max_khz` / `external_max_khz` force immediate drops even inside the 20 ms downscale hold window; missing/invalid PPMU measurements hold `safe_fallback_khz`.

## 4. Runtime PM Audit & Isolated Fixes

| Subsystem | Finding | Change | Default |
|---|---|---|---|
| Camera (`exynos9810-csis`) | Calls `devm_pm_runtime_enable()` + `pm_runtime_resume_and_get()`/`put()` with **no `dev_pm_ops`**, and reads `CSIS_VERSION` before `pm_runtime_resume_and_get()` | Added `csis_pm_ops` (`vb2_is_streaming(&csis->queue)` guard), guarded probe MMIO read, opt-in autosuspend | `csis_pm_autosuspend=0` |
| Audio (`exynos9810-abox`) | `devm_clk_bulk_get_all_enabled()` keeps all A-Box clocks enabled permanently even when idle | Added opt-in runtime PM clock gating around PCM open/close (500 ms autosuspend) | `abox_runtime_pm=0` |
| Storage (`ufs-exynos`) | `spm_lvl = UFS_PM_LVL_5` already set for system sleep; no runtime Hibern8 test toggle (`60-gtactive3wifi-pm.rules` pins `scsi` to `on`) | Added opt-in `e9810_rpm_hibern8` selecting `UFS_PM_LVL_3` | `e9810_rpm_hibern8=0` |
| GPU (`pd_g3d`) | `t575-gpu-first-desktop.patch` removes `power-domains`; `common.dtsi` sets `samsung,bringup-keep-on`. Panfrost runtime suspends (~96.8%), G3D genpd remains on | Left untouched for safety; documented below as HW validation item | unchanged |
| PCIe (`pcie-exynos9810`) | Deliberately disables ASPM (L1.2 requires `PCIE_IA` CDR-reset sequencer) | Left untouched for safety | unchanged |
| Wi-Fi/BT (`brcmfmac` / `hci_bcm`) | `nm-wifi-powersave.conf` sets `wifi.powersave = 3` (PM2); `system-sleep-wifi.sh` unloads `brcmfmac` because D3 returns `-5` | Left untouched; D3/L1SS remains an open upstream/driver item | unchanged |

## 5. TuneD Integration

All four profiles preserved in `pmos/aports/device/testing/samsung-gtactive3-common/tuned/`:
- `powersave.conf` (flagged existing `rate_limit_us=5000` +4.65% quiet idle A/B/A regression from `docs/t575-power-audit-2026-11-25.md`; commented MIF placeholder `421–1014 MHz`)
- `balanced-battery.conf` (new; keeps live `150 us`; commented MIF placeholder `421–1352 MHz`)
- `balanced.conf` (new; keeps live `150 us`; commented MIF placeholder `421–1794 MHz`)
- `throughput-performance.conf` (kept zram/dirty_bytes/readahead drops; commented MIF placeholder `1014–1794 MHz`)
- `tuned/powersave-script.sh` kept source-stage only (not wired into `APKBUILD`).

`gtactive3wifi-input-boost.c` fixes:
1. `restore_floors()` no longer clobbers an external `scaling_min_freq == scaling_max_freq` pin when our last written floor was `<= max`.
2. Added `SIGUSR1` handler to refresh floors against updated `scaling_max_freq` caps without restarting the daemon.
3. Added strict `parse_khz()` numeric validation (`strtol` endptr/errno/non-negative check).

## 6. Offline Tests & ARM64 Compilation

All run on remote x86_64 host with `aarch64-linux-gnu-gcc 13.3.0` against pinned Linux `f47d223627f80cb7a1eb14c585fe6cb35de5e984` + full r39 patch stack (`--fuzz=0`):

- `bash tests/r40-memory-pm/run.sh`: **8/8 passed** (ASan + UBSan clean, `-Wall -Wextra -Werror`, headers extracted directly from tracked patches, default-off parameter check).
- `bash tests/input-boost/run.sh`: **10/10 passed** (includes new `SIGUSR1` cap-refresh and external `min==max` pin regression tests).
- `python3 ci/t575-aport-checksums.py`: **PASS**.
- `python3 ci/t575-phosh-preflight.py source`: **PASS**.
- `python3 -I tests/config/test_config.py`: **15/15 passed**.
- `python3 scripts/t575-ect/test_ect_capture.py` + `test_limits.py`: **8/8 passed**.
- **ARM64 compile (opt-in `configs/t575-r40-memory-pm.config`):** zero errors/warnings for:
  - `drivers/devfreq/event/exynos-ppmu.o`
  - `drivers/soc/samsung/exynos9810-bw.o`
  - `drivers/devfreq/exynos9810-mem-devfreq.o`
  - `drivers/gpu/drm/exynos9810/exynos9810_dpu.o`
  - `drivers/gpu/drm/panfrost/panfrost_devfreq.o`
  - `drivers/media/platform/samsung/exynos9810-csis/exynos9810-csis.o`
  - `sound/soc/samsung/exynos9810-abox.o`
  - `drivers/ufs/host/ufs-exynos.o`
- **ARM64 compile (default `config-postmarketos-exynos9810.aarch64`, `CONFIG_EXYNOS9810_BW_PROTECT=n`):** zero errors/warnings for `exynos9810_dpu.o` and `panfrost_devfreq.o`.

## 7. Required Physical Hardware Validation (Primary Team)

Do **not** enable any item by default until verified on SM-T575 with r35 recovery available:

1. **PPMU base addresses & beat width:** Locate/confirm physical MMIO base addresses of DMC/MIF/DPU/G3D PPMUs from TRM or safe read-only audit; verify `CNT_AUTO` (`0x30`), `BIT(24)` Q-channel disable, and whether data counts are bytes or 16-byte beats.
2. **ACPM/FVMAP backend:** Validate live MIF/INT OPPs and dependency enforcement, connect via `exynos9810_mem_register_backend()`, confirm `get_freq_khz()` returns `0` when unknown, then trial `enable_scaling=1` with display active (verify zero underruns on 1200×1920@60 during idle→heavy→idle transitions).
3. **TREX QoS necessity:** Read current bootloader values of `DPU0..2`, `SMC0..3`, `SN_BUSC_M0..3`, `SCI` before testing any `enable_trex_qos=1` writes.
4. **Runtime PM trials (one knob per boot):**
   - `exynos9810_abox.abox_runtime_pm=1`: confirm headphone + speaker playback/stop/restart produces zero xruns or dead clocks.
   - `exynos9810_csis.csis_pm_autosuspend=1`: confirm camera capture start/stop/repeat succeeds cleanly.
   - `ufs_exynos.e9810_rpm_hibern8=1` (with udev `power/control=auto` override on test only): confirm zero I/O errors/link resets.
   - `pd_g3d` genpd re-enablement: separate regulator/clock/D-TZPC audit before removing `t575-gpu-first-desktop.patch` or `samsung,bringup-keep-on`.
5. **TuneD `powersave` `rate_limit_us`:** Re-measure quiet screen-on and active workloads combining caps with `150 us` vs `5000 us`.

## 8. Out of Scope / Untouched

Unmodified by design (owned by primary team): ACPM firmware IPC, FVMAP / active silicon limits, direct MIF/INT hardware requests, clock readback, ECT recovery scripts, bootchain, firmware signing, private keys, PMU retention / C2 / hotplug, and verified r39 baseline / r35 recovery.
