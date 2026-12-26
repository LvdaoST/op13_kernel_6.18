#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

export PATH=/root/host-tools/bin:/usr/lib/llvm-22/bin:$PATH
export LIBCLANG_PATH=${LIBCLANG_PATH:-/usr/lib/llvm-22/lib}
export CCACHE_DIR=${CCACHE_DIR:-$ROOT/.ccache}
export JOBS=${JOBS:-8}
export FEAT_ZRAM_LZ4KD=${FEAT_ZRAM_LZ4KD:-0}
export FEAT_ZRAM_LZ4K=${FEAT_ZRAM_LZ4K:-0}
export FEAT_ZRAM_LZ4K_OPLUS=${FEAT_ZRAM_LZ4K_OPLUS:-0}
export ZRAM_DEF_COMP=${ZRAM_DEF_COMP:-}
export ZRAM_SIZE=${ZRAM_SIZE:-9126805504}
export KPM_MODE=${KPM_MODE:-N/A}
export KPN_TOOLS_DIR=${KPN_TOOLS_DIR:-}

PROFILE=${OP13_PROFILE:-upstream}
MANAGER=${MANAGER:-${OP13_MANAGER:-official}}
case "$MANAGER" in ksu618|"") MANAGER=official ;; esac
export MANAGER
export FEAT_BBG=${FEAT_BBG:-0}
export FEAT_NETFILTER=${FEAT_NETFILTER:-1}
export FEAT_CCM=${FEAT_CCM:-1}
export FEAT_UNICODE_BYPASS=${FEAT_UNICODE_BYPASS:-0}
export FEAT_SCHED_HMBIRD=${FEAT_SCHED_HMBIRD:-1}
export FEAT_DROID_SPACES=${FEAT_DROID_SPACES:-1}
export FEAT_SUSFS=${FEAT_SUSFS:-0}
export FEAT_REKERNEL=${FEAT_REKERNEL:-0}
export BBG_BLOCK_BOOT=${BBG_BLOCK_BOOT:-0}
export BBG_BLOCK_RECOVERY=${BBG_BLOCK_RECOVERY:-0}
export OP13_PERF=${OP13_PERF:-1}
export OP13_LOGGER=${OP13_LOGGER:-0}
export OP13_MEMCOMP=${OP13_MEMCOMP:-0}
for _var in \
	KSU_FULL_NAME_FORMAT KSU_VERSION_FULL KSU_VERSION_OVERRIDE \
	MANAGER_SIG_SIZE MANAGER_SIG_HASH MANAGER_SIG_SIZE2 MANAGER_SIG_HASH2 \
	MANAGER_APK MANAGER_APK_URL MANAGER_VERSION_OVERRIDE \
	MANAGER_VERSION_FULL_FORMAT FINASU_MANAGER_VERSION_OVERRIDE \
	REKERNEL_REPO REKERNEL_BRANCH REKERNEL_COMMIT \
	BBG_REPO BBG_COMMIT ZRAM_DEF_COMP ZRAM_SIZE KPM_MODE KPN_TOOLS_DIR \
	KSU_VERSION_MODE; do
	if [ "${!_var+x}" = x ]; then export "$_var"; fi
done
STAMP=${OP13_BUILD_STAMP:-$(date +%Y%m%d-%H%M)}
STATUS=$ROOT/out/local-stage-status.tsv

mkdir -p "$ROOT/out"
: > "$STATUS"

run_required() {
	local name=$1
	shift
	echo "===== $name ====="
	bash "$@"
	printf '%s\trequired\t0\n' "$name" >> "$STATUS"
}

run_optional() {
	local name=$1
	shift
	echo "===== $name ====="
	local rc=0
	bash "$@" || rc=$?
	printf '%s\toptional\t%s\n' "$name" "$rc" >> "$STATUS"
}

run_required fetch scripts/fetch.sh
run_required manager scripts/fetch_manager.sh "$MANAGER"
run_required apk scripts/prepare_manager_apk.sh
if [ -f out/manager-apk.env ]; then
	set -a
	. out/manager-apk.env
	set +a
fi
run_required gki scripts/build_gki.sh
run_optional soc scripts/build_soc.sh
run_optional tp scripts/build_tp.sh
run_optional oplus scripts/build_oplus.sh
run_optional extra scripts/build_extra.sh
run_optional vendor scripts/build_vendor.sh
run_optional display scripts/build_display.sh
run_required bootimg scripts/build_bootimg.sh
run_required ak3 scripts/build_ak3.sh
run_required test-stocklike scripts/test_ak3.sh out/boot/AnyKernel3-op13.zip
run_required test-bootfull scripts/test_ak3.sh out/boot/AnyKernel3-op13.zip out/boot/boot-full.img
bash scripts/package_local.sh "$PROFILE" "$STAMP"
