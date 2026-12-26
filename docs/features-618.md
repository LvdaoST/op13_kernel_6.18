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
| `FEAT_SUSFS` | supported | Applies the KernelSU SUSFS enable patch and the 6.18.70 kernel port, then enables `CONFIG_KSU_SUSFS` and its default subfeatures. Both patches are reverted when the key is `0`. |

Defaults are `FEAT_NETFILTER=1`, `FEAT_CCM=1`, `FEAT_DROID_SPACES=1`, and the remaining supported
keys are `0`. This preserves the existing 6.18 baseline unless a user opts into additional changes.

## SUSFS port provenance

Upstream `simonpunk/susfs4ksu` still has no 6.18 branch, so the port starts from
`gki-android16-6.12` at commit `645cbae074d0` and incorporates the public 6.18 adaptation maintained
by `WildKernels/GKI_KernelSU_SUSFS` at commit `a93af777e8b1`.

The resulting self-contained patches are:

- `patches/ksu_susfs_6.18.patch`: official KernelSU SUSFS hooks.
- `patches/susfs_6.18.patch`: SUSFS 6.18.70 kernel changes, including the 6.18 mount-id xarray,
  hlist mount fields, SELinux `cred_security_struct`, path-walk flag, prototype and page-compat
  adaptations.

Both patches apply cleanly to the locked 6.18.70 tree and KernelSU commit, and reverse cleanly when
`FEAT_SUSFS=0`.

## Not yet safe to enable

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
- SUSFS and all `CONFIG_KSU_SUSFS_*` options survived `olddefconfig`.
- A full `make Image modules` with `FEAT_SUSFS=1` completed successfully.
- The linked `vmlinux` contains `susfs_init`, `susfs_is_inode_sus_path` and `ksu_handle_vfs_fstat`.
- With `FEAT_SUSFS=0`, both patches reverted cleanly and `CONFIG_KSU_SUSFS` was absent from the
  regenerated configuration.
- SUSFS has not yet been tested on a phone.
