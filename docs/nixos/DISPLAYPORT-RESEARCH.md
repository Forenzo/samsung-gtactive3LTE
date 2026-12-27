# SM-T575 Native DisplayPort Alt Mode — Research & Scaffold Report

**Status:** Research complete; opt-in compile-tested AUX/bridge scaffold added (`patches/nixos/0002-drm-exynos9810-dp-scaffold.patch`, `CONFIG_DRM_EXYNOS9810_DP=n` by default). **NOT hardware-verified on SM-T575.**

## 1. Hardware Capability vs Current Mainline Support

- **Samsung SM-T575 commercial specs** (`samsung.com/ie/business`, `samsung.com/au/business`, `news.samsung.com/ca`) list **USB 3.1 Gen 1 Type-C** and wired **Samsung DeX via USB-C→HDMI** (MHL: No). Unlike the Note10 Lite (SM-N770F, USB 2.0-only), the Galaxy Tab Active3 hardware platform is expected to wire DisplayPort Alt Mode lanes — **but exact PCB mux/redriver/GPIO routing must be confirmed from the stock SM-T575 DTBO** rather than assumed from Galaxy S9 (`starlte`).
- **Current Linux 7.3.0 (`gtactive3`) support:** Internal DSI panel only (`drivers/gpu/drm/exynos9810/exynos9810_dpu.c`, `CONFIG_DRM_EXYNOS9810_DPU=y`). No DisplayPort DRM bridge, USB/DP combo PHY driver, orientation/SBU mux driver, or MAX77705 PD/VDM Alt Mode registration exists yet.

## 2. Open-Source Reference Comparison

| Source | License | SoC / Generation | Architecture | Reusability for SM-T575 |
|---|---|---|---|---|
| [`freeza-inc/bm-galaxy-sm9ne-plus-exynos`](https://github.com/freeza-inc/bm-galaxy-sm9ne-plus-exynos) | GPL-2.0 (`Samsung Electronics Co., Ltd.`) | **Exynos 9810** (S9 / S9+) | Legacy Android `fbdev/exynos/dpu_9810/` (`displayport_drv.c`, `displayport_reg.c`, `displayport_edid.c`, `regs-displayport.h`, `secdp_aux_control.c`, `decon_displayport.c`) | **Primary register & sequence provenance.** Exact 9810 DP v1.4 register offsets (`0x11090000`) and AUX controller protocol; do not import the legacy `fbdev`/ION stack verbatim. |
| Local reference DTS `starlte_16.dts` | GPL-2.0 | **Exynos 9810** (S9) | DT nodes `displayport@0x11090000`, `displayport_phy@110A0000`, `dp_dma` | **Exact base addresses, IRQ (`0xf8`), clocks, IOMMU, PHY isolation (`0x704`).** GPIO pins (`expander_gpios`, `gpg0-4`) are **S9-specific** and must NOT be copied to SM-T575 without stock T575 DTBO verification. |
| `android.googlesource.com/kernel/google-modules/display/samsung/` | GPL-2.0 | GS101 / GS201 / Zuma (`cal_9820+`) | Modern DRM/KMS `exynos_drm_dp.c` | **Architectural reference only.** Newer SoC register layout/CAL; useful pattern for bridging Samsung DP to `drm_bridge` + `drm_dp_aux`, not register-compatible with 9810. |
| Mainline `drivers/gpu/drm/exynos/exynos_dp.c` | GPL-2.0 | Exynos 5 (`analogix_dp`) | `samsung,exynos5-dp` bridge | **Not compatible** with Exynos 9810 DP v1.4 controller (`0x11090000`). |
| Mainline `drivers/usb/typec/altmodes/displayport.c` | GPL-2.0 | Generic USB Type-C | Standard DP Alt Mode class driver | **Directly reusable** once `max77705-usbc` exposes `typec_port`, PD/VDM callbacks, and `typec_mux`. |

## 3. Subsystem-by-Subsystem Technical Gap Matrix

| Subsystem | Exynos 9810 Reference (`starlte`) | Current SM-T575 Mainline Tree | Work Required |
|---|---|---|---|
| **DP Controller** | `displayport@0x11090000` (`0xffff`), IRQ `0xf8`, `aclk` (`<0x19 0x352>`), `power-domain <0xc>`, IOMMUs | Absent from `exynos9810-gtactive3*.dts*` | Full DRM bridge driver (AUX scaffold started in `0002-drm-exynos9810-dp-scaffold.patch`; still needs link training, SST1 video timing/MSA, HPD IRQ). |
| **USB/DP Combo PHY** | `displayport_phy@110A0000`, `phy-exynos-usbdrd.c` (`usbdp_combo_phy_reg`, PMU isolation `0x704`) | `exynos9810_usbdrd_phy` (`0x11100000`) only initializes **USB 2.0 HS UTMI+** (`phy_cfg_exynos850`). No PIPE3 / DP lane mux. | Extend `phy-exynos5-usbdrd.c` with Exynos 9810 PIPE3 + DP combo PHY lane config (2-lane DP + USB3 or 4-lane DP, flip orientation). |
| **USB-C PD / VDM** | Vendor `max77705` USB-PD / CCIC manager | `max77705-usbc` masks PD & VDM IRQs and only registers `usb_role_switch` | Register `typec_port`, handle Discover Identity / SVIDs / Modes / Enter Mode / Status Update / Configure VDMs, drive `typec_altmode_register_driver`. |
| **Orientation & SBU Mux** | `dp,aux_sw_oe`, `dp,sbu_sw_sel`, `dp,usb_con_sel` (board-specific GPIOs) | Unverified on SM-T575 PCB | Verify exact SM-T575 DTBO GPIOs or I2C redriver (e.g., PTN36502 / PS5169 / analog switch) before wiring mux toggles. |
| **HPD (Hotplug)** | `SYSTEM_HPD_CONTROL` (`0x0028`, bit 8 `HPD_STATUS`) + PD Attention VDM | Not wired | Combine VDM Attention HPD state with `SYSTEM_HPD_CONTROL` force/status bits. |
| **AUX & EDID** | `0x1000..0x104C` (`AUX_CONTROL`, `AUX_TRANSACTION_START`, `AUX_REQUEST_CONTROL`, `AUX_TX/RX_DATA_SET0..3`) | **Scaffolded** in `exynos9810_dp.c` (`drm_dp_aux.transfer()`, gated by `enable_hw_access=0`) | Test DPCD/EDID reads after PHY/mux/PD are live (`drm_get_edid()` over `&dp->aux.ddc`). |
| **Link Training & DPU** | `SYSTEM_MAIN_LINK_BANDWIDTH` (`0x000C`), `LANE_COUNT` (`0x0010`), `SST1_VIDEO_*` (`0x5400..`), `dp_dma`, DECON external output | `exynos9810_dpu.c` handles single internal DSI CRTC only | Add secondary DECON/DPU CRTC path (or external display encoder) + DP CR/EQ link training + voltage/pre-emphasis tables. |

## 4. Known Samsung Vendor Driver Bugs to Avoid

Prior Exynos 9810/9820 open-source research (including `note10lite-droidian` notes) flagged two vendor-stack bugs that any mainline port must avoid:
1. Empty `MANAGER_DisplayPort_Configure_ACKED` switch case in `usbpd_manager.c`.
2. Missing `ccic_cable_state` assignment in `displayport_usb_typec_notification_proceed()`.

Using Linux's standard `drivers/usb/typec/altmodes/displayport.c` + `drm_dp_aux` state machine eliminates both vendor pitfalls cleanly.

## 5. Opt-In Compile-Tested Scaffold

- **Patch:** [`patches/nixos/0002-drm-exynos9810-dp-scaffold.patch`](../../patches/nixos/0002-drm-exynos9810-dp-scaffold.patch)
- **Kconfig:** `CONFIG_DRM_EXYNOS9810_DP` (`default n`) — NOT enabled in `sm-t575` or `sm-t575-hw-exp`.
- **Independent Nix target:** `packages.aarch64-linux.kernel-exynos9810-hw-exp-dp` (`enableDisplayPort = true`).
- **Runtime guard:** `enable_hw_access` defaults to `false` (`0400`) so probing never touches registers until SM-T575 DTBO wiring is confirmed.
- **Verification performed:**
  - `patch -p1 --fuzz=0 --dry-run` passed cleanly against Linux `7.3.0`.
  - `exynos9810_dp.o` cross-compiled cleanly with `aarch64-linux-gnu-gcc` (zero warnings, zero errors) using Linux `7.3.0` DRM bridge API (`struct drm_atomic_commit *`, `.atomic_create_state`).
- **Hardware verification:** **NONE** (compile-test only).

## 6. Required SM-T575 Stock DTBO Verification Checklist

Before enabling `enable_hw_access=1` or writing PHY/mux code:
1. Extract the stock **SM-T575** Android DTBO (do **not** reuse S9 `starlte` GPIOs).
2. Confirm `displayport@11090000` is `status = "okay"` and record exact `reg`, `interrupts`, `clocks`, `iommus`, `power-domain`.
3. Record exact `displayport_phy@110a0000` / `phy@11100000` PMU isolation offsets and tuning parameters.
4. Identify the exact USB-C SuperSpeed / SBU mux or redriver IC (`dp,aux_sw_oe`, `dp,sbu_sw_sel`, `dp,usb_con_sel` or I2C switch) and its power supplies.
5. Check whether any DP/PD microcontroller firmware blob is required.
