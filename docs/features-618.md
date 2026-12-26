# Linux 6.18 feature adaptation

Date: 2026-12-26

The 6.18 adapter keeps the original one-click configuration names. Only features enabled with
`=1` modify or configure the kernel tree; disabling them removes the injected source/config hooks
where the upstream tree allows it.

## Supported

| Key | State | Integration |
| --- | --- | --- |
| `FEAT_UNICODE_BYPASS` | supported | Applies `patches/unicode_6.1+.patch`; 6.1+ patch applies to 6.18 with fuzz. Reverts when disabled. |
| `FEAT_REKERNEL` | supported | Fetches ReKernel-X LKM-Source and builds it into `Image` as `drivers/rekernel_x` with `CONFIG_REKERNEL_X=y`; disabling removes the directory and Kbuild hooks. |
| `FEAT_BBG` | supported | Fetches Baseband-guard commit `48d9fdea643b`, mounts it under `security/baseband-guard`, and honors `BBG_BLOCK_BOOT` / `BBG_BLOCK_RECOVERY`. Disabling removes the copy, symlink and Kconfig/Makefile hooks. |
| `FEAT_DROID_SPACES` | supported | Enables the Linux 6.18 in-tree `NTSYNC` plus SysV IPC, namespaces, cgroups, overlayfs, devtmpfs and tmpfs xattrs; disabling turns off the added non-baseline options. |
| `FEAT_NETFILTER` | supported | Enables the full original 6.6 ipset/bitmap/hash set, IPv4/IPv6 NAT, TTL/HL, addrtype, recent, ECN, NFLOG and MACVLAN set through `tools/config_gki.sh`. |
| `FEAT_CCM` | supported | Applies `perf/patches/0002-bbr3.patch` when `OP13_PERF=0`, or uses the same patch already applied by performance tuning; configures 6.18 BBRv3 (`CONFIG_TCP_CONG_BBR`, `DEFAULT_TCP_CONG="bbr"`), FQ/CAKE/ETS/HTB and ECN. |
| `FEAT_SCHED_HMBIRD` | supported | Keeps HMBird II on 6.18 by default; `0` skips its GKI patches and driver build, removing a previously built `oplus_bsp_sched_ext.ko`. |
| `FEAT_SUSFS` | supported | Applies the 6.18.70 SUSFS kernel port and the manager-specific KernelSU integration (see below). |

Defaults are `FEAT_NETFILTER=1`, `FEAT_CCM=1`, `FEAT_DROID_SPACES=1`,
`FEAT_SCHED_HMBIRD=1`, and the remaining keys are `0` unless the user config enables them.
When `OP13_PERF=1`, BBRv3 is part of the performance-tuning baseline; setting `FEAT_CCM=0`
does not remove that baseline patch (it only controls the non-perf path and CCM Kconfig).

## SUSFS manager integration

The SUSFS kernel-side port is self-contained in `patches/susfs_6.18.patch` (derived from
`simonpunk/susfs4ksu` `gki-android16-6.12` at `645cbae074d0` plus the public 6.18 adaptation in
`WildKernels/GKI_KernelSU_SUSFS` at `a93af777e8b1`).

| Manager | Driver source | KernelSU-side integration | Required config |
| --- | --- | --- | --- |
| `official` | `src/KernelSU-LKM` | Applies `patches/ksu_susfs_6.18.patch` | `KSU_SUSFS` + default SUSFS subfeatures |
| `bakasu` | `src/manager-bakasu` | Source already has inline SUSFS hooks; official KSU patch is skipped | `KSU_SUSFS`, `KSU_MULTI_MANAGER_SUPPORT`, inline hook |
| `finasu` | `src/manager-finasu` | Source already has tracepoint + SUSFS extension; official KSU patch is skipped | `KSU_HOOK_TRACEPOINT`, `KSU_DYNAMIC_MANAGER`, `KSU_SUSFS`, tracepoint backend |
| `sukisu` | `src/manager-sukisu` **builtin-new** | Source already has inline SUSFS hooks; official KSU patch is skipped | `KSU_SUSFS`, `KSU_SUSFS_INLINE_HOOK`, `KSU_LSM_SECURITY_HOOKS`, KPM off |

`FEAT_SUSFS=0` reverses the kernel-side patch and removes `fs/susfs.c` and the SUSFS headers.
For `official`, it also reverses the KernelSU hook patch. For non-official managers, their own
source tree remains untouched and the SUSFS Kconfig switches are disabled.

### SukiSU builtin-new notes

- SukiSU `main` (including manager CI commit `b0aa6060`) has no `KSU_SUSFS` Kconfig; SUSFS
  requires the `builtin-new` driver source (6.6-verified `5a3ec414`). The manager APK remains the
  rolling Codeberg `manager-ci` APK and is not required to share the driver commit.
- SukiSU builtin-new's unity `kernel/Makefile` sets `-g0` and is incompatible with 6.18's
  `CONFIG_GENDWARFKSYMS`/BTF pipeline. `patches/sukisu_6.18_skip_gendwarfksyms.patch` adds
  `skip_gendwarfksyms := 1` for that object only, preserving DWARF/BTF for the rest of the kernel.

## Build hooks

- `scripts/build_gki.sh` prints the feature matrix, prepares the tree, and records a feature
  signature in `out/.ksu-manager` so changing manager/features re-runs `prep_common.sh` from the
  pinned clean tree instead of layering patches on stale state.
- `tools/config_gki.sh` applies the 6.18 feature Kconfig, runs `olddefconfig`, and verifies the
  selected feature options with `features_verify_config`.
- `scripts/features_618.sh` contains fetching, patching, Kbuild integration, cleanup and config.
- `tools/prep_common.sh` and `scripts/build_vendor.sh` gate HMBird II patches/driver on
  `FEAT_SCHED_HMBIRD`.

## Validation performed

- `FEAT_NETFILTER=1`: full original 6.6 netfilter/ipset option set survives `olddefconfig`
  (`IP_SET_MAX=65534`, hash/bitmap variants, IPv6 NAT, TTL/HL, recent, ECN, NFLOG, MACVLAN).
- `FEAT_CCM=1` with `OP13_PERF=1`: BBRv3 patch applied by perf tuning; `CONFIG_TCP_CONG_BBR=y`
  and `DEFAULT_TCP_CONG="bbr"` verified.
- `FEAT_CCM=1` with `OP13_PERF=0`: `perf/patches/0002-bbr3.patch` applies cleanly and the same
  BBRv3 Kconfig survives `olddefconfig`.
- `FEAT_BBG=1` with `BBG_BLOCK_BOOT=1` / `BBG_BLOCK_RECOVERY=1`: both Kconfig options and
  `baseband_guard` in `CONFIG_LSM` survive `olddefconfig`.
- Full `make Image modules` succeeded with all supported features enabled for:
  - official KernelSU (`6.18.70-palaziks.ShiftPorts`, 104 modules);
  - BakaSU `4ccbfff0` (inline SUSFS symbols present in `vmlinux`);
  - FinaSU `4a9b5d6a` (tracepoint + SUSFS + preinit);
  - SukiSU Nova `builtin-new` `5a3ec414` (inline SUSFS + KPM disabled).
- Feature-off cleanup verified: `FEAT_SUSFS=0` removes `fs/susfs.c`/headers, `FEAT_BBG=0` removes
  `Baseband-guard`, `FEAT_REKERNEL=0` removes `drivers/rekernel_x`, `FEAT_CCM=0` with
  `OP13_PERF=0` reverses BBRv3, and `FEAT_SCHED_HMBIRD=0` skips/reverts both HMBird II GKI patches.
- SUSFS/BakaSU/FinaSU/SukiSU builds have not yet been flashed or tested on the phone.
