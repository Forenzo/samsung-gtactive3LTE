# Duranium NixOS Binary Caching Guide (N0/N1)

This document describes how Duranium NixOS reuses binary outputs so kernel rebuilds are decoupled from userspace development, without requiring paid infrastructure.

## Caching Layers

1. **Official NixOS binary cache (`cache.nixos.org`)**
   - Always enabled first in `nix/modules/common/base.nix`.
   - Supplies standard `aarch64-linux` userspace packages (`systemd`, OpenSSH, NetworkManager, diagnostic tools, toolchains) directly from upstream without compiling them on CI or on-device.
   - `flake.nix` pins the same `nixpkgs` unstable release tarball revision (`23bf3288d87fd6d46b0f2ef6e7050b770839f5d6`) used by `vanilla-mobile-nixos` (`f44a57a3b77fa6b94b82a1e689795c10e0cb8aa1`).

2. **Free GitHub Actions Nix Cache (`DeterminateSystems/magic-nix-cache-action`)**
   - Enabled automatically in `.github/workflows/t575-nixos-build.yml` whenever `CACHIX_AUTH_TOKEN` is not configured.
   - Stores newly built custom store paths (e.g. `kernel-exynos9810`, its `modules`/`dev` outputs, and `gtactive3-usb-prep`) directly in GitHub Actions' built-in cache (free 10 GB per repository, LRU-evicted, no external accounts or secrets required).
   - Configured with `use-gha-cache: true`, `use-flakehub: false`, `upstream-cache: https://cache.nixos.org`, and `diagnostic-endpoint: ""` so official `cache.nixos.org` paths are never duplicated and no telemetry is sent.
   - Scoped to GitHub Actions CI only (not publicly pullable by local machines or tablets).

3. **Project-specific custom cache (Cachix — optional, free tier supported)**
   - Stores our custom outputs that are not in `cache.nixos.org`:
     - `packages.aarch64-linux.kernel-exynos9810` (and its split `modules`/`dev` outputs)
     - `packages.aarch64-linux.kernel-exynos9810-configfile` (exposed separately following the `vanilla-mobile-nixos` `pkgs/linux-kernel/default.nix` pattern)
     - `packages.aarch64-linux.gtactive3-usb-prep`
     - custom system derivations and initrd closures
   - Public open-source projects can use Cachix's free community tier **after owner approval**. No paid cache or cloud infrastructure has been created by this branch.
   - Note: `vanilla-mobile-nixos`'s own Cachix cache (`vanilla-mobile-nixos.cachix.org`) is **not** enabled automatically because this N0/N1 branch does not consume SDM845/Hyprland packages from it, and substituter trust keys should only be added for caches you explicitly decide to trust.

## Why Userspace-Only Changes Reuse the Kernel

In `nix/pkgs/linux-exynos9810/default.nix`, the kernel derivation uses `lib.fileset.toSource` scoped strictly to the files listed in `pmos/aports/device/testing/linux-postmarketos-exynos9810/APKBUILD`:

- `gtactive3.patch`, `0156-rtc-s5m-S2MPS18-RTC-over-ACPM-Exynos-9810.patch`
- `t575-gpu-first-desktop.patch`, `t575-rt5665-calibration-recovery.patch`, `t575-s2idle-wfi.patch`, `t575-power-management.patch`
- `t575-r36-transition.patch`, `t575-r38-power.patch`, `t575-r39-power.patch`
- `gtactive3lte_transport64.c`, `t575_tas2562_locked.c`, `t575-headphones.dtsi`
- `config-postmarketos-exynos9810.aarch64`

Because it does **not** depend on the full repository tree (`./.`), changes to:
- `nix/modules/**`
- `nix/pkgs/rootfs-image/**`, `nix/pkgs/efi-boot-bundle/**`
- `.github/workflows/**`
- `docs/**`

do **not** change `packages.aarch64-linux.kernel-exynos9810.drvPath`. When a cache is configured, CI and developer machines download the cached kernel output immediately and rebuild only changed userspace layers.

## Required GitHub Repository Secrets (Optional)

The workflow `.github/workflows/t575-nixos-build.yml` runs cleanly even without secrets configured. To enable persistent Cachix caching:

1. Create a Cachix cache owned by the project maintainer (no credentials are committed to this repository).
2. Add these repository secrets under **Settings → Secrets and variables → Actions**:
   - `CACHIX_CACHE_NAME` — name of the Cachix binary cache (e.g. your cache slug).
   - `CACHIX_AUTH_TOKEN` — write token used by CI to push newly built store paths (leave unset for read-only pulls on forks/PRs).
3. On pull requests or when `CACHIX_AUTH_TOKEN` is absent, the workflow never fails — if `CACHIX_CACHE_NAME` is set, it configures read-only cache pulls; otherwise it falls back cleanly to `cache.nixos.org` + local builds.
4. For downstream NixOS devices wanting to pull from your cache, add the cache's **public** substituter URL and **public** signing key (`trusted-public-keys`) in an out-of-tree config or a future reviewed module commit. Never commit `CACHIX_AUTH_TOKEN`.

## Self-Hosted / Local Alternative (No Paid SaaS)

If Cachix quotas are ever insufficient for full kernel/rootfs artifacts:
- Serve a read-only local Nix binary cache over SSH (`ssh-ng://...`) or HTTP (`nix serve` / `attic` self-hosted on hardware you already own).
- Pass `--option extra-substituters ... --option extra-trusted-public-keys ...` on the build host or device.
- Keep `cache.nixos.org` enabled first so only project-specific derivations consume private storage.
