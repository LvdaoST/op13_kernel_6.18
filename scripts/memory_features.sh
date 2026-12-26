#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
C=$ROOT/src/common
PATCH_REPO=${ZRAM_PATCH_REPO:-https://github.com/Numbersf/SukiSU_patch.git}
PATCH_COMMIT=${ZRAM_PATCH_COMMIT:-547ae94bcaec53d030398f857950c64662043a5d}

any_zram() {
	[ "${FEAT_ZRAM_LZ4KD:-0}" = 1 ] ||
	[ "${FEAT_ZRAM_LZ4K:-0}" = 1 ] ||
	[ "${FEAT_ZRAM_LZ4K_OPLUS:-0}" = 1 ]
}

fetch_patch() {
	local dst=$ROOT/.patches/SukiSU_patch
	if [ ! -d "$dst/.git" ]; then
		mkdir -p "$ROOT/.patches"
		git clone -q --filter=blob:none "$PATCH_REPO" "$dst"
	fi
	git -C "$dst" fetch -q --filter=blob:none origin "$PATCH_COMMIT" 2>/dev/null || true
	git -C "$dst" checkout -q "$PATCH_COMMIT"
}

append_once() {
	local file=$1 marker=$2 block=$3
	grep -qF "$marker" "$file" && return 0
	printf '\n%s\n%s\n%s\n' "$marker" "$block" "$marker" >> "$file"
}

prepare_zram() {
	local p
	any_zram || return 0
	fetch_patch
	p=$ROOT/.patches/SukiSU_patch/other/zram

	rm -rf "$C/lib/lz4k" "$C/lib/lz4kd" "$C/lib/lz4k_oplus"
	cp -a "$p/lz4k/lib/lz4k" "$C/lib/lz4k"
	cp -a "$p/lz4k/lib/lz4kd" "$C/lib/lz4kd"
	cp -a "$p/lz4k_oplus" "$C/lib/lz4k_oplus"
	cp -f "$p/lz4k/include/linux/lz4k.h" "$C/include/linux/lz4k.h"
	cp -f "$p/lz4k/include/linux/lz4kd.h" "$C/include/linux/lz4kd.h"
	cp -f "$p/lz4k_oplus/lz4k.h" "$C/include/linux/lz4k_oplus.h"
	sed -i 's/#include "lz4k.h"/#include <linux\/lz4k_oplus.h>/' \
		"$C/lib/lz4k_oplus/lz4k.c" \
		"$C/lib/lz4k_oplus/lz4k_compress.c" \
		"$C/lib/lz4k_oplus/lz4k_decompress.c"

	cat > "$C/lib/lz4k/Makefile" <<'EOF'
obj-$(CONFIG_CRYPTO_LZ4K) += lz4k_encode.o lz4k_decode.o
EOF
	cat > "$C/lib/lz4kd/Makefile" <<'EOF'
ccflags-y += -O3
obj-$(CONFIG_CRYPTO_LZ4KD) += lz4kd_encode.o lz4kd_decode.o
EOF
	cat > "$C/lib/lz4k_oplus/Makefile" <<'EOF'
obj-$(CONFIG_CRYPTO_LZ4K_OPLUS) += lz4k_compress.o lz4k_decompress.o
EOF

	cp -f "$ROOT/features/zram/crypto_lz4k.c" "$C/crypto/lz4k.c"
	cp -f "$ROOT/features/zram/crypto_lz4kd.c" "$C/crypto/lz4kd.c"
	cp -f "$ROOT/features/zram/crypto_lz4k_oplus.c" "$C/crypto/lz4k_oplus.c"

	append_once "$C/lib/Makefile" "# LVDAO_ZRAM_LIBS" \
		"obj-\$(CONFIG_CRYPTO_LZ4K) += lz4k/
obj-\$(CONFIG_CRYPTO_LZ4KD) += lz4kd/
obj-\$(CONFIG_CRYPTO_LZ4K_OPLUS) += lz4k_oplus/"
	append_once "$C/crypto/Makefile" "# LVDAO_ZRAM_CRYPTO" \
		"obj-\$(CONFIG_CRYPTO_LZ4K) += lz4k.o
obj-\$(CONFIG_CRYPTO_LZ4KD) += lz4kd.o
obj-\$(CONFIG_CRYPTO_LZ4K_OPLUS) += lz4k_oplus.o"
	append_once "$C/crypto/Kconfig" "# LVDAO_ZRAM_KCONFIG" \
		"config CRYPTO_LZ4K
	tristate \"LZ4K compression algorithm\"
	select CRYPTO_ALGAPI
	select CRYPTO_ACOMP2

config CRYPTO_LZ4KD
	tristate \"LZ4KD compression algorithm\"
	select CRYPTO_ALGAPI
	select CRYPTO_ACOMP2

config CRYPTO_LZ4K_OPLUS
	tristate \"LZ4K OPLUS compression algorithm\"
	select CRYPTO_ALGAPI
	select CRYPTO_ACOMP2"
}

prepare_kpatch() {
	local mode=${KPM_MODE:-N/A}
	case "$mode" in KPM|KPN) ;; *) return 0 ;; esac
	cat > "$C/mm/memblock_reserve_shim.c" <<'EOF'
// SPDX-License-Identifier: GPL-2.0-only
#include <linux/module.h>
#include <linux/numa.h>
#include <linux/types.h>

extern int __memblock_reserve(phys_addr_t base, phys_addr_t size, int nid,
			      int flags);

int memblock_reserve(phys_addr_t base, phys_addr_t size);

int memblock_reserve(phys_addr_t base, phys_addr_t size)
{
	return __memblock_reserve(base, size, NUMA_NO_NODE, 0);
}
EXPORT_SYMBOL(memblock_reserve);
EOF
	append_once "$C/mm/Makefile" "# LVDAO_KPATCH_SHIM" \
		"obj-y += memblock_reserve_shim.o"
}

cmd=${1:-prepare}
case "$cmd" in
	prepare)
		prepare_zram
		prepare_kpatch
		;;
	config)
		cfg=${2:?memory_features.sh config needs a config path}
		ops=()
		[ "${FEAT_ZRAM_LZ4KD:-0}" = 1 ] && ops+=(-e CRYPTO_LZ4KD)
		[ "${FEAT_ZRAM_LZ4K:-0}" = 1 ] && ops+=(-e CRYPTO_LZ4K)
		[ "${FEAT_ZRAM_LZ4K_OPLUS:-0}" = 1 ] && ops+=(-e CRYPTO_LZ4K_OPLUS)
		if [ ${#ops[@]} -gt 0 ]; then
			"$C/scripts/config" --file "$cfg" "${ops[@]}"
		fi
		;;
	*)
		echo "usage: memory_features.sh prepare|config <file>" >&2
		exit 2
		;;
esac
