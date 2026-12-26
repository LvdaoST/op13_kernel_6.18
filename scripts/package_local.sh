#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
if [ -f out/manager-apk.env ]; then
	set -a
	. out/manager-apk.env
	set +a
fi

PROFILE=${1:-upstream}
STAMP=${2:-$(date +%Y%m%d-%H%M)}
MANAGER=${MANAGER:-${OP13_MANAGER:-official}}
OUT_BASE=${OP13_OUTPUT_DIR:-/mnt/e/oneplus13-build/out}
COMMIT=$(git rev-parse --short=12 HEAD)
PKG="$OUT_BASE/staging/${STAMP}-6.18-${PROFILE}-${COMMIT}"

for f in out/gki/arch/arm64/boot/Image out/gki/.config out/boot/AnyKernel3-op13.zip \
	out/boot/boot-full.img src/pins.lock locks/current.lock; do
	[ -f "$f" ] || { echo "package_local: missing $f" >&2; exit 1; }
done

rm -rf -- "$PKG"
mkdir -p "$PKG/logs" "$PKG/other" "$PKG/source"

cp -f out/boot/AnyKernel3-op13.zip "$PKG/AnyKernel3-op13.zip"
cp -f out/boot/boot-full.img "$PKG/other/boot-full-diagnostic.img"
cp -f out/gki/arch/arm64/boot/Image "$PKG/other/Image"
cp -f out/gki/.config "$PKG/other/config"
cp -f out/gki/Module.symvers "$PKG/other/Module.symvers"
cp -f src/pins.lock "$PKG/other/pins.lock"
cp -f locks/current.lock "$PKG/other/current.lock"
cp -f locks/managers.lock "$PKG/other/managers.lock"
cp -f out/local-stage-status.tsv "$PKG/logs/" 2>/dev/null || true
{
	printf 'FEAT_ZRAM_LZ4KD=%s\n' "${FEAT_ZRAM_LZ4KD:-0}"
	printf 'FEAT_ZRAM_LZ4K=%s\n' "${FEAT_ZRAM_LZ4K:-0}"
	printf 'FEAT_ZRAM_LZ4K_OPLUS=%s\n' "${FEAT_ZRAM_LZ4K_OPLUS:-0}"
	printf 'ZRAM_DEF_COMP=%s\n' "${ZRAM_DEF_COMP:-}"
	printf 'ZRAM_SIZE=%s\n' "${ZRAM_SIZE:-9126805504}"
	printf 'KPM_MODE=%s\n' "${KPM_MODE:-N/A}"
	printf 'KPN_TOOLS_DIR=%s\n' "${KPN_TOOLS_DIR:-}"
} > "$PKG/other/memory-features.txt"

if [ "${FEAT_ZRAM_LZ4KD:-0}" = 1 ] || [ "${FEAT_ZRAM_LZ4K:-0}" = 1 ] || [ "${FEAT_ZRAM_LZ4K_OPLUS:-0}" = 1 ]; then
	algo=${ZRAM_DEF_COMP:-}
	if [ -z "$algo" ]; then
		if [ "${FEAT_ZRAM_LZ4KD:-0}" = 1 ]; then
			algo=lz4kd
		elif [ "${FEAT_ZRAM_LZ4K_OPLUS:-0}" = 1 ]; then
			algo=lz4k_oplus
		else
			algo=lz4k
		fi
	fi
	ZRAM_MODULE_TOOL=${ZRAM_MODULE_TOOL:-/mnt/d/oneplus13-baka/release/build/make-zram-module.sh}
	if [ -f "$ZRAM_MODULE_TOOL" ]; then
		bash "$ZRAM_MODULE_TOOL" "$PKG" "$STAMP" "$algo" "${ZRAM_SIZE:-9126805504}"
	else
		echo "package_local: zram module tool not found: $ZRAM_MODULE_TOOL" >&2
		exit 1
	fi
fi

APK_NAME=
if [ -n "${MANAGER_APK:-}" ] && [ -f "$MANAGER_APK" ]; then
	APK_NAME=$(basename "$MANAGER_APK")
	cp -f "$MANAGER_APK" "$PKG/$APK_NAME"
elif [ -n "${MANAGER_APK_URL:-}" ]; then
	APK_NAME=Manager-${MANAGER}.apk
	curl -fsSL --retry 3 "$MANAGER_APK_URL" -o "$PKG/$APK_NAME"
fi

for f in out/*.log out/*.txt; do
	[ -f "$f" ] && cp -f "$f" "$PKG/logs/"
done
for d in out/vendor-log out/tp-log out/oplus-log out/extra-log out/walt-log out/display-log; do
	[ -d "$d" ] && cp -a "$d" "$PKG/logs/"
done

{
	uname -a
	/usr/lib/llvm-22/bin/clang --version | head -1
	rustc --version
	LIBCLANG_PATH=/usr/lib/llvm-22/lib /root/host-tools/bin/bindgen --version
	/root/host-tools/bin/pahole --version
	ccache --version | head -1
} > "$PKG/other/toolchain.txt"

git archive --format=tar HEAD | zstd -T0 -3 -q -o "$PKG/source/build-repo.tar.zst"

dirs=()
for d in src ref_8550 vendor .features .patches out/vendor/op13/tree out/vendor/op15/tree \
	out/display out/walt out/oplus out/extra; do
	[ -e "$d" ] && dirs+=("$d")
done

tar --exclude='.git' --exclude='*.o' --exclude='*.ko' --exclude='*.a' \
	--exclude='*.cmd' --exclude='.*.cmd' --exclude='*.d' --exclude='*.tmp' \
	--exclude='modules.order' --exclude='Module.symvers' \
	-I 'zstd -T0 -3 -q' -cf "$PKG/source/kernel-source.tar.zst" "${dirs[@]}"

{
	printf 'repository_commit=%s\n' "$(git rev-parse HEAD)"
	printf 'profile=%s\n' "$PROFILE"
	printf 'manager=%s\n' "$MANAGER"
	printf 'manager_commit=%s\n' "$(awk -F '\t' -v id="$MANAGER" '$1 == id { print $3 }' locks/managers.lock)"
	printf 'manager_apk_commit=%s\n' "${MANAGER_APK_COMMIT:-}"
	printf 'manager_apk=%s\n' "${APK_NAME:-not_bundled}"
	printf 'manager_signature_size=%s\n' "${MANAGER_SIG_SIZE:-}"
	printf 'manager_signature_hash=%s\n' "${MANAGER_SIG_HASH:-}"
	printf 'manager_version_override=%s\n' "${MANAGER_VERSION_OVERRIDE:-}"
	printf 'build_stamp=%s\n' "$STAMP"
	printf 'kernel_release=%s\n' "$(cat out/gki/include/config/kernel.release)"
	printf 'pins_lock_sha256=%s\n' "$(sha256sum src/pins.lock | cut -d' ' -f1)"
	printf 'build_repo_archive_sha256=%s\n' "$(sha256sum "$PKG/source/build-repo.tar.zst" | cut -d' ' -f1)"
	printf 'kernel_source_archive_sha256=%s\n' "$(sha256sum "$PKG/source/kernel-source.tar.zst" | cut -d' ' -f1)"
} > "$PKG/source/MANIFEST.txt"

cat > "$PKG/README.txt" <<EOF
Kernel: $(cat out/gki/include/config/kernel.release)
Profile: $PROFILE
State: STAGING - not yet validated on the phone

Flash: AnyKernel3-op13.zip
Do not flash other/boot-full-diagnostic.img.
The full boot image is retained only for diagnostics.
EOF

(
	cd "$PKG"
	find . -type f ! -name 'SHA256SUMS.txt' -print0 | sort -z | xargs -0 sha256sum
) > "$PKG/SHA256SUMS.txt"

echo "$PKG"
