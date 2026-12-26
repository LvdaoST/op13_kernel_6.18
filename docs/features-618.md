# Linux 6.18 feature adaptation

Date: 2026-12-26

The feature adapter keeps the original one-click configuration names. Only features enabled with
`=1` modify or configure the kernel tree.

## Supported

| Key | State | Integration |
| --- | --- | --- |
| `FEAT_UNICODE_BYPASS` | supported | Applies `patches/unicode_6.1+.patch`; the 6.1+ patch applies to 6.18 with fuzz. Reverts when disabled. |
| `FEAT_REKERNEL` | supported | Fetches ReKernel-X LKM-Source and builds it into `Image` as `drivers/rekernel_x` with `CONFIG_REKERNEL_X=y`. |
| `FEAT_BBG` | supported | Fetches Baseband-guard commit `48d9fdea643b` and mounts it under `security/baseband-guard`. Boot/recovery blocking remains off. |
| `FEAT_DROID_SPACES` | supported | Enables the Linux 6.18 in-tree `NTSYNC` plus SysV IPC, namespaces, cgroups, overlayfs, devtmpfs and tmpfs xattrs. |
| `FEAT_NETFILTER` | supported | `tools/config_gki.sh` only enables its 6.18 `NF_SW` set when this key is `1`. |
| `FEAT_CCM` | supported with `OP13_PERF=1` | BBRv3 is supplied by the 6.18 performance patch `perf/patches/0002-bbr3.patch`. It is not independently enabled when performance tuning is off. |

Defaults are `FEAT_NETFILTER=1`, `FEAT_CCM=1`, `FEAT_DROID_SPACES=1`, and the remaining supported
keys are `0`. This preserves the existing 6.18 baseline unless a user opts into additional changes.

## Not yet safe to enable

### SUSFS

The upstream `simonpunk/susfs4ksu` repository has no 6.18 branch. The newest branch is
`gki-android16-6.12` at commit `645cbae074d0`.

The KernelSU patch applies cleanly to the pinned official KernelSU commit. The 6.12 kernel patch
does not apply cleanly to 6.18:

- `fs/namespace.c`: hunks 4 and 7 fail
- `fs/stat.c`: hunks 1 and 2 fail
- `mm/memory.c`: hunk 2 fails
- `scripts/kallsyms.c`: hunk 1 fails

`FEAT_SUSFS=1` therefore stops with an explicit error instead of producing a partially patched
kernel. A 6.18 port must be reviewed and built before this key can be enabled.

### KPM / KPN

`KPM_MODE=KPN` and `KPM_MODE=KPM` still rely on the 6.6 image layout. They are not ported to
6.18 and currently stop with an explicit error.

## Build hooks

- `scripts/build_gki.sh` prints the feature capability matrix, then calls `features_prepare`.
- `tools/config_gki.sh` applies supported Kconfig changes after the performance configuration and
  runs `olddefconfig` again.
- `scripts/features_618.sh` contains fetching, patching, Kbuild integration and configuration.

## Validation performed

- Unicode patch applied successfully to the 6.18.70 tree.
- ReKernel-X compiled successfully into `drivers/rekernel_x/built-in.a`.
- Baseband-guard compiled successfully: `baseband_guard.o`, tracing and block helpers all built,
  with `CONFIG_BBG=y` and `baseband_guard` present in `CONFIG_LSM`.
- `CONFIG_NTSYNC=y`, `CONFIG_REKERNEL_X=y`, `CONFIG_UNICODE=y` and `CONFIG_BBG=y` all survived
  `olddefconfig`.
- A combined full GKI build was started for these features; the feature objects compiled before
  the run was stopped to avoid spending the handoff window on a cold full rebuild. A final linked
  `Image` still needs to be produced before phone testing.
