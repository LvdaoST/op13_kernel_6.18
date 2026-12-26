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
[ "$MANAGER" = finasu ] && KMAKE+=(KSU_REQUIRE_PREINIT=1)
[ -n "${KSU_VERSION_FULL:-}" ] && KMAKE+=(KSU_VERSION_FULL="$KSU_VERSION_FULL")
[ -n "${KSU_VERSION_OVERRIDE:-}" ] && KMAKE+=(KSU_VERSION="$KSU_VERSION_OVERRIDE")
prep_sig=$(
	printf 'manager=%s perf=%s logger=%s memcomp=%s hmbird=%s kpm=%s bbg=%s susfs=%s rekernel=%s unicode=%s ccm=%s netfilter=%s droid=%s\n' \
		"$MANAGER" "${OP13_PERF:-1}" "${OP13_LOGGER:-0}" "${OP13_MEMCOMP:-0}" \
		"${FEAT_SCHED_HMBIRD:-1}" "${KPM_MODE:-N/A}" "${FEAT_BBG:-0}" "${FEAT_SUSFS:-0}" \
		"${FEAT_REKERNEL:-0}" "${FEAT_UNICODE_BYPASS:-0}" "${FEAT_CCM:-1}" \
		"${FEAT_NETFILTER:-1}" "${FEAT_DROID_SPACES:-1}" | sha256sum | cut -d' ' -f1
)
STAMP=$ROOT/out/.ksu-manager
PREPARED=0
if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$prep_sig" ] \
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
	printf '%s\n' "$prep_sig" > "$STAMP"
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
