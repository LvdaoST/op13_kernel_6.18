#!/bin/bash
# build_gki.sh: ACK 6.18 with the port's edits and config -> out/gki (Image, in-tree modules), and
# the in-tree modules installed (stripped) under out/gki-staging.
set -e
. "$(dirname "$0")/env.sh"
MANAGER=${MANAGER:-${OP13_MANAGER:-official}}
export MANAGER
if [ "$MANAGER" != official ]; then
	[ -n "${MANAGER_SIG_SIZE:-}" ] && KMAKE+=(KSU_EXPECTED_SIZE="$MANAGER_SIG_SIZE")
	[ -n "${MANAGER_SIG_HASH:-}" ] && KMAKE+=(KSU_EXPECTED_HASH="$MANAGER_SIG_HASH")
	[ -n "${MANAGER_SIG_SIZE2:-}" ] && KMAKE+=(KSU_EXPECTED_SIZE2="$MANAGER_SIG_SIZE2")
	[ -n "${MANAGER_SIG_HASH2:-}" ] && KMAKE+=(KSU_EXPECTED_HASH2="$MANAGER_SIG_HASH2")
fi
[ -n "${KSU_VERSION_FULL:-}" ] && KMAKE+=(KSU_VERSION_FULL="$KSU_VERSION_FULL")
[ -n "${KSU_FULL_NAME_FORMAT:-}" ] && KMAKE+=(KSU_FULL_NAME_FORMAT="$KSU_FULL_NAME_FORMAT")
[ -n "${KSU_VERSION_OVERRIDE:-}" ] && KMAKE+=(KSU_VERSION_OVERRIDE="$KSU_VERSION_OVERRIDE")
[ "$MANAGER" = finasu ] && KMAKE+=(KSU_REQUIRE_PREINIT=1)
STAMP=$ROOT/out/.ksu-manager
PREP_CODE_HASH=$(cat "$ROOT/tools/prep_common.sh" "$ROOT/tools/config_gki.sh" "$ROOT/scripts/build_gki.sh" | sha256sum | cut -d' ' -f1)
PREP_SIGNATURE="$MANAGER|code=$PREP_CODE_HASH|perf=${OP13_PERF:-1}|logger=${OP13_LOGGER:-0}|memcomp=${OP13_MEMCOMP:-0}|kpm=${KPM_MODE:-N/A}|bbg=${FEAT_BBG:-0}|nf=${FEAT_NETFILTER:-0}|ccm=${FEAT_CCM:-0}|unicode=${FEAT_UNICODE_BYPASS:-0}|hmbird=${FEAT_SCHED_HMBIRD:-0}|droid=${FEAT_DROID_SPACES:-0}|susfs=${FEAT_SUSFS:-0}|susfs_src=${SUSFS_SOURCE:-}|rekernel=${FEAT_REKERNEL:-0}|lz4kd=${FEAT_ZRAM_LZ4KD:-0}|lz4k=${FEAT_ZRAM_LZ4K:-0}|lz4k_oplus=${FEAT_ZRAM_LZ4K_OPLUS:-0}|zram_size=${ZRAM_SIZE:-}"
PREPARED=0
if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$PREP_SIGNATURE" ] \
	&& [ -e "$C/fs/nomount" ] && [ -L "$C/drivers/kernelsu" ]; then
	PREPARED=1
fi
if [ "$PREPARED" = 0 ]; then
	common_rev=$(awk -F '\t' '$1 == "src/common" { print $3 }' "$ROOT/src/pins.lock")
	[ -n "$common_rev" ] || { echo "build_gki: src/common missing from src/pins.lock"; exit 1; }
	git -C "$C" reset --hard "$common_rev" >/dev/null
	git -C "$C" clean -fd >/dev/null
	rm -rf "$ROOT/out/gki/drivers/kernelsu"
fi
if [ "$PREPARED" = 0 ]; then
	bash "$ROOT/tools/prep_common.sh"
	mkdir -p "$ROOT/out"
	printf '%s\n' "$PREP_SIGNATURE" > "$STAMP"
fi
. "$ROOT/scripts/features_618.sh"
features_status
features_prepare "$C"
bash "$ROOT/scripts/memory_features.sh" prepare
bash "$ROOT/tools/config_gki.sh" "$C" "$O"
start=$(date +%s)
# KernelSU (drivers/kernelsu, built in) includes SELinux's generated headers
# (flask.h, av_permissions.h) from the object tree: made first, so they are there for it
{ "${KMAKE[@]}" "${AFDO[@]}" -j"$J" security/selinux/ && "${KMAKE[@]}" "${AFDO[@]}" -j"$J" Image modules; } > "$ROOT/out/gki-build.log" 2>&1 || {
	grep -E ': (fatal )?error: |\*\*\* ' "$ROOT/out/gki-build.log" | head -30
	echo "build_gki: FAILED after $(( $(date +%s) - start )) s"
	exit 1
}
rm -rf "$ROOT/out/gki-staging"
"${KMAKE[@]}" INSTALL_MOD_PATH="$ROOT/out/gki-staging" INSTALL_MOD_STRIP=1 modules_install > /dev/null
# the build/ and source/ links lead back into the tree (the artifact upload would follow them)
rm -f "$ROOT"/out/gki-staging/lib/modules/*/build "$ROOT"/out/gki-staging/lib/modules/*/source
grep -qE '^6\.18\.[0-9]+-palaziks\.ShiftPorts$' "$O/include/config/kernel.release" \
	|| { echo "build_gki: kernel release is $(cat "$O/include/config/kernel.release")"; exit 1; }
echo "build_gki: built in $(( $(date +%s) - start )) s: $(cat "$O/include/config/kernel.release"), \
$(find "$ROOT/out/gki-staging" -name '*.ko' | wc -l) modules, $(grep -c ' warning: ' "$ROOT/out/gki-build.log") warnings"
