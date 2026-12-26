# Linux 6.18 memory feature adaptation

## Result

The original one-click keys are now mapped to the 6.18 build:

| Key | 6.18 mapping | Status |
| --- | --- | --- |
| `FEAT_ZRAM_LZ4KD` | `CONFIG_CRYPTO_LZ4KD=y`, scomp name `lz4kd` | Built into Image |
| `FEAT_ZRAM_LZ4K` | `CONFIG_CRYPTO_LZ4K=y`, scomp name `lz4k` | Built into Image |
| `FEAT_ZRAM_LZ4K_OPLUS` | `CONFIG_CRYPTO_LZ4K_OPLUS=y`, scomp name `lz4k_oplus` | Built into Image |
| `ZRAM_DEF_COMP` | Default algorithm written into the generated KernelSU switch module | Package hook implemented |
| `ZRAM_SIZE` | `disksize` written by the generated KernelSU switch module | Package hook implemented |
| `KPM_MODE=KPN` | `kptools` + `kpimg` patch on the final Image before boot packing | Image patch verified |
| `KPM_MODE=KPM` | `patch_linux` patch on the final Image before boot packing | Image patch verified |
| `KPN_TOOLS_DIR` | Directory containing `kptools-linux` and `kpimg-linux` | Honored |

All keys default to disabled.

## ZRAM implementation

The 6.6 patch registered lz4k/lz4kd through the legacy `crypto_alg` compress API. The 6.18
OnePlus `oplus_bsp_hybridswap_zram.ko` uses `crypto_has_acomp()` and `crypto_alloc_acomp()`, so
the old registration is not sufficient even when the algorithm is present in the kernel.

The 6.18 adaptation registers all three algorithms through the scomp API:

- `crypto/lz4k.c` -> `lz4k-scomp`
- `crypto/lz4kd.c` -> `lz4kd-scomp`
- `crypto/lz4k_oplus.c` -> `lz4k_oplus-scomp`

The implementation sources are fetched from `Numbersf/SukiSU_patch` at commit
`547ae94bcaec53d030398f857950c64662043a5d`, then copied into `lib/lz4k`, `lib/lz4kd` and
`lib/lz4k_oplus`.

`ZRAM_DEF_COMP` and `ZRAM_SIZE` do not change the GKI zram core. On the OnePlus 13 the active
device is created by the vendor hybridswap module. They are applied by generating the existing
KernelSU ZRAM switch module into the package when a ZRAM algorithm is enabled.

## KPN / KPM implementation

Both tools initially failed on 6.18 because `memblock_reserve()` became a `static inline` wrapper
around `__memblock_reserve()` and no longer had a callable kallsyms symbol.

When `KPM_MODE=KPN` or `KPM_MODE=KPM`, the build adds an optional `memblock_reserve` compatibility
symbol in `mm/memblock_reserve_shim.c`. With that symbol:

- KPN produced a patched Image and reported `patched=true`.
- KPM `patch_linux` produced `oImage`.
- The final `boot-full.img` kernel reports KPN `patched=true`.

The shim is not added when KPM/KPN is disabled.

## Build verification

Build inputs used:

- Linux 6.18.70 ACK tree
- LLVM 22.1.8
- `FEAT_ZRAM_LZ4KD=1`
- `FEAT_ZRAM_LZ4K=1`
- `FEAT_ZRAM_LZ4K_OPLUS=1`
- `KPM_MODE=KPN`

Verified:

- All three scomp wrappers and implementation objects compile.
- `out/gki/.config` contains all three `CONFIG_CRYPTO_LZ4*` options.
- `vmlinux` contains `lz4k_scomp`, `lz4kd_scomp` and `lz4k_oplus_scomp`.
- The final Image contains `lz4k-scomp`, `lz4kd-scomp` and `lz4k_oplus-scomp`.
- KPN and KPM both patch the 6.18.70 Image.
- `scripts/build_bootimg.sh` invokes the patch hook before constructing `boot-full.img`.
- The kernel extracted from `boot-full.img` reports KPN `patched=true`.
- The original KernelSU ZRAM switch module generator creates a valid module zip for `lz4kd`
  and 8.5 GiB.
- Toggling all ZRAM features and KPM/KPN from 1 to 0 removes injected source files, headers,
  Kbuild/Kconfig blocks and stale per-feature object files. Toggling back to 1 restores them.

## Remaining validation and risks

- No phone flash was performed. Runtime `crypto_has_acomp()`, `/proc/crypto`, switching
  `comp_algorithm`, swapoff/reset/swapon behavior and actual compression ratio still require
  on-device verification.
- KPN and KPM patched images have not been booted on the phone.
- KPN prints warnings for unavailable `printk` and CFI symbols, then uses `_printk`; the patch
  completes, but runtime behavior remains unverified.
- The ZRAM switch module depends on the existing
  `/mnt/d/oneplus13-baka/release/build/make-zram-module.sh`; the package hook fails clearly if that
  tool is absent.
