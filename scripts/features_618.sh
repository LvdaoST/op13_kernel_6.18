#!/usr/bin/env bash

FEATURE_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ROOT=${ROOT:-$FEATURE_ROOT}

FEAT_BBG=${FEAT_BBG:-0}
FEAT_REKERNEL=${FEAT_REKERNEL:-0}
FEAT_SUSFS=${FEAT_SUSFS:-0}
FEAT_UNICODE_BYPASS=${FEAT_UNICODE_BYPASS:-0}
FEAT_NETFILTER=${FEAT_NETFILTER:-1}
FEAT_CCM=${FEAT_CCM:-1}
FEAT_DROID_SPACES=${FEAT_DROID_SPACES:-1}
FEAT_SCHED_HMBIRD=${FEAT_SCHED_HMBIRD:-1}
BBG_BLOCK_BOOT=${BBG_BLOCK_BOOT:-0}
BBG_BLOCK_RECOVERY=${BBG_BLOCK_RECOVERY:-0}
KPM_MODE=${KPM_MODE:-N/A}

REKERNEL_REPO=${REKERNEL_REPO:-https://github.com/myflavor/ReKernel-X.git}
REKERNEL_BRANCH=${REKERNEL_BRANCH:-main}
REKERNEL_COMMIT=${REKERNEL_COMMIT:-}
BBG_REPO=${BBG_REPO:-https://github.com/vc-teahouse/Baseband-guard.git}
BBG_COMMIT=${BBG_COMMIT:-48d9fdea643bcb41d204541400e9d8656b97a54f}

features_status() {
	echo "6.18 feature support:"
	echo "  FEAT_UNICODE_BYPASS=1  supported (6.1+ patch, 6.18 fuzz)"
	echo "  FEAT_REKERNEL=1        supported (ReKernel-X LKM-Source built-in)"
	echo "  FEAT_BBG=1             supported (Baseband-guard LSM; block flags honored)"
	echo "  FEAT_DROID_SPACES=1    supported (NTSYNC is in Linux 6.18)"
	echo "  FEAT_NETFILTER=1       supported (config_gki NF_SW)"
	echo "  FEAT_CCM=1             supported (BBRv3; independent of OP13_PERF)"
	echo "  FEAT_SCHED_HMBIRD=1    supported (HMBird II; 0 skips its patches/driver)"
	echo "  FEAT_SUSFS=1           supported per manager (official/bakasu/sukisu/finasu)"
	echo "  KPM_MODE=KPN|KPM       supported by memory_features.sh"
}

features_die() {
	echo "features_618: $*" >&2
	exit 1
}

manager_id() {
	case "${MANAGER:-${OP13_MANAGER:-official}}" in
		ksu618|"") printf 'official' ;;
		*) printf '%s' "${MANAGER:-${OP13_MANAGER:-official}}" ;;
	esac
}

manager_source() {
	local mgr=$1
	case "$mgr" in
		official) printf '%s' "$ROOT/src/KernelSU-LKM" ;;
		bakasu|sukisu|finasu) printf '%s' "$ROOT/src/manager-$mgr" ;;
		*) features_die "unknown manager: $mgr" ;;
	esac
}

feature_patch() {
	local root=$1 patch_file=$2 label=$3
	[ -f "$patch_file" ] || features_die "$label: missing patch $patch_file"
	if (cd "$root" && patch -p1 -F 3 --forward --dry-run --reverse < "$patch_file" >/dev/null 2>&1); then
		echo "$label: already applied"
		return 0
	fi
	if ! (cd "$root" && patch -p1 -F 3 --forward --dry-run < "$patch_file" >/dev/null 2>&1); then
		features_die "$label: patch does not apply"
	fi
	(cd "$root" && patch -p1 -F 3 --forward < "$patch_file" >/dev/null)
	echo "$label: applied"
}

feature_unpatch() {
	local root=$1 patch_file=$2 label=$3
	[ -f "$patch_file" ] || return 1
	if (cd "$root" && patch -p1 -F 3 --forward --dry-run --reverse < "$patch_file" >/dev/null 2>&1); then
		(cd "$root" && patch -p1 -F 3 --reverse < "$patch_file" >/dev/null)
		echo "$label: reverted"
		return 0
	fi
	return 1
}

feature_git_patch() {
	local root=$1 patch_file=$2 label=$3
	[ -f "$patch_file" ] || features_die "$label: missing patch $patch_file"
	if git -C "$root" apply --reverse --check "$patch_file" >/dev/null 2>&1; then
		echo "$label: already applied"
		return 0
	fi
	git -C "$root" apply --check "$patch_file" \
		|| features_die "$label: patch does not apply"
	git -C "$root" apply "$patch_file"
	echo "$label: applied"
}

feature_git_unpatch() {
	local root=$1 patch_file=$2 label=$3
	[ -f "$patch_file" ] || return 1
	if git -C "$root" apply --reverse --check "$patch_file" >/dev/null 2>&1; then
		git -C "$root" apply --reverse "$patch_file"
		echo "$label: reverted"
		return 0
	fi
	return 1
}

feature_fetch() {
	local dir=$1 repo=$2 branch=$3 commit=$4
	if [ -d "$dir/.git" ]; then
		echo "$dir"
		return 0
	fi
	mkdir -p "$(dirname "$dir")"
	git clone -q --filter=blob:none "$repo" "$dir" ||
		features_die "cannot fetch $repo"
	if [ -n "$commit" ]; then
		git -C "$dir" checkout -q "$commit" || features_die "cannot checkout $commit"
	else
		git -C "$dir" checkout -q "$branch" || features_die "cannot checkout $branch"
	fi
	echo "$dir"
}

feature_rekernel() {
	local src=$1 repo_dir source_dir
	repo_dir=$(feature_fetch "$ROOT/.features/rekernel-x" "$REKERNEL_REPO" "$REKERNEL_BRANCH" "$REKERNEL_COMMIT")
	source_dir=$repo_dir/LKM-Source
	[ -d "$source_dir" ] || features_die "ReKernel-X: LKM-Source not found"

	rm -rf "$src/drivers/rekernel_x"
	mkdir -p "$src/drivers/rekernel_x"
	cp -a "$source_dir/." "$src/drivers/rekernel_x/"
	sed -i 's/^obj-m[[:space:]]*[:+]*=[[:space:]]*rekernel_x\.o$/obj-$(CONFIG_REKERNEL_X) += rekernel_x.o/' \
		"$src/drivers/rekernel_x/Makefile"
	grep -q '^obj-$(CONFIG_REKERNEL_X).*rekernel_x\.o' "$src/drivers/rekernel_x/Makefile" ||
		features_die "ReKernel-X: Makefile conversion failed"

	cat > "$src/drivers/rekernel_x/Kconfig" <<'EOF'
menuconfig REKERNEL_X
	bool "ReKernel-X"
	depends on MODULES && KPROBES
	help
	  Kernel-side binder, signal and network hooks used by tombstone tools.
EOF

	sed -i '/source "drivers\/rekernel_x\/Kconfig"/d' "$src/drivers/Kconfig"
	sed -i '/CONFIG_REKERNEL_X.*+= rekernel_x\//d' "$src/drivers/Makefile"
	sed -i '/^endmenu/i source "drivers/rekernel_x/Kconfig"' "$src/drivers/Kconfig"
	printf 'obj-$(CONFIG_REKERNEL_X) += rekernel_x/\n' >> "$src/drivers/Makefile"
	echo "ReKernel-X: integrated from $repo_dir"
}

feature_unrekernel() {
	local src=$1
	rm -rf "$src/drivers/rekernel_x"
	sed -i '/source "drivers\/rekernel_x\/Kconfig"/d' "$src/drivers/Kconfig"
	sed -i '/CONFIG_REKERNEL_X.*+= rekernel_x\//d' "$src/drivers/Makefile"
	echo "ReKernel-X: disabled and removed"
}

feature_bbg() {
	local src=$1 repo_dir
	repo_dir=$(feature_fetch "$ROOT/.features/bbg" "$BBG_REPO" main "$BBG_COMMIT")
	rm -rf "$src/Baseband-guard"
	mkdir -p "$src/Baseband-guard"
	cp -a "$repo_dir/." "$src/Baseband-guard/"

	rm -rf "$src/security/baseband-guard"
	ln -s ../Baseband-guard "$src/security/baseband-guard"
	grep -q 'CONFIG_BBG' "$src/security/Makefile" 2>/dev/null ||
		printf '\nobj-$(CONFIG_BBG) += baseband-guard/\n' >> "$src/security/Makefile"
	if ! grep -q 'security/baseband-guard/Kconfig' "$src/security/Kconfig" 2>/dev/null; then
		python3 - "$src/security/Kconfig" <<'PY'
import sys
p = sys.argv[1]
lines = open(p).read().split('\n')
for i in range(len(lines) - 1, -1, -1):
    if lines[i].strip() == 'endmenu':
        lines.insert(i, 'source "security/baseband-guard/Kconfig"')
        break
else:
    raise SystemExit('security/Kconfig: no endmenu')
open(p, 'w').write('\n'.join(lines))
PY
	fi
	echo "BBG: integrated from $repo_dir"
}

feature_unbbg() {
	local src=$1
	[ -L "$src/security/baseband-guard" ] && rm -f "$src/security/baseband-guard"
	rm -rf "$src/Baseband-guard"
	sed -i '/CONFIG_BBG.*baseband-guard/d' "$src/security/Makefile"
	sed -i '/source "security\/baseband-guard\/Kconfig"/d' "$src/security/Kconfig"
	echo "BBG: disabled and removed"
}

feature_susfs_validate_manager() {
	local mgr=$1 src=$2
	case "$mgr" in
		official)
			[ -f "$src/kernel/Kbuild" ] || features_die "official KernelSU source missing: $src"
			;;
		bakasu|finasu)
			grep -q 'config KSU_SUSFS' "$src/kernel/Kconfig" 2>/dev/null \
				|| features_die "$mgr source does not provide KSU_SUSFS (need its SUSFS-capable source)"
			;;
		sukisu)
			grep -q 'config KSU_SUSFS' "$src/kernel/Kconfig" 2>/dev/null \
				|| features_die "SukiSU SUSFS needs the builtin-new driver source (current source has no KSU_SUSFS)"
			;;
		*) features_die "unknown manager for SUSFS: $mgr" ;;
	esac
}

feature_susfs_cleanup_files() {
	local src=$1
	rm -f "$src/fs/susfs.c" "$src/include/linux/susfs.h" "$src/include/linux/susfs_def.h"
}

features_prepare() {
	local src=$1
	local mgr manager_src bbr_patch
	mgr=$(manager_id)
	manager_src=$(manager_source "$mgr")
	bbr_patch="$ROOT/perf/patches/0002-bbr3.patch"
	[ -d "$src" ] || features_die "kernel source missing: $src"
	[ -d "$manager_src" ] || features_die "manager source missing: $manager_src"
	if [ "$mgr" = "sukisu" ]; then
		feature_git_patch "$manager_src" "$ROOT/patches/sukisu_6.18_skip_gendwarfksyms.patch" \
			"SukiSU drop -g0 (GENDWARFKSYMS)"
	fi

	if [ "$FEAT_SUSFS" = "1" ]; then
		feature_susfs_validate_manager "$mgr" "$manager_src"
		feature_patch "$src" "$ROOT/patches/susfs_6.18.patch" "SUSFS"
		if [ "$mgr" = "official" ]; then
			feature_patch "$manager_src" "$ROOT/patches/ksu_susfs_6.18.patch" "KernelSU SUSFS"
		else
			echo "SUSFS: $mgr source already provides KernelSU SUSFS hooks; skipping official ksu patch"
		fi
	else
		if feature_unpatch "$src" "$ROOT/patches/susfs_6.18.patch" "SUSFS"; then
			feature_susfs_cleanup_files "$src"
		fi
		if [ "$mgr" = "official" ]; then
			feature_unpatch "$manager_src" "$ROOT/patches/ksu_susfs_6.18.patch" "KernelSU SUSFS" || true
		fi
	fi
	if [ "$FEAT_UNICODE_BYPASS" = "1" ]; then
		feature_patch "$src" "$ROOT/patches/unicode_6.1+.patch" "Unicode bypass"
	else
		feature_unpatch "$src" "$ROOT/patches/unicode_6.1+.patch" "Unicode bypass" || true
	fi
	if [ "$FEAT_REKERNEL" = "1" ]; then
		feature_rekernel "$src"
	else
		feature_unrekernel "$src"
	fi
	if [ "$FEAT_BBG" = "1" ]; then
		feature_bbg "$src"
	else
		feature_unbbg "$src"
	fi
	if [ "$FEAT_CCM" = "1" ] && [ "${OP13_PERF:-1}" != "1" ]; then
		feature_git_patch "$src" "$bbr_patch" "CCM BBRv3"
	elif [ "$FEAT_CCM" = "1" ]; then
		echo "CCM: BBRv3 is already applied by OP13_PERF=1"
	elif [ "${OP13_PERF:-1}" != "1" ]; then
		feature_git_unpatch "$src" "$bbr_patch" "CCM BBRv3" || true
	else
		echo "CCM: OP13_PERF=1 includes BBRv3; leaving perf patch in place"
	fi
}

features_apply_config() {
	local src=$1 cfg=$2
	local mgr sc
	mgr=$(manager_id)
	sc=("$src/scripts/config" --file "$cfg")

	if [ "$FEAT_REKERNEL" = "1" ]; then
		"${sc[@]}" -e REKERNEL_X
	else
		"${sc[@]}" -d REKERNEL_X
	fi
	if [ "$FEAT_BBG" = "1" ]; then
		"${sc[@]}" -e BBG \
			--set-str LSM "landlock,lockdown,yama,loadpin,safesetid,selinux,smack,tomoyo,apparmor,bpf,baseband_guard"
		if [ "$BBG_BLOCK_BOOT" = "1" ]; then
			"${sc[@]}" -e BBG_BLOCK_BOOT
		else
			"${sc[@]}" -d BBG_BLOCK_BOOT
		fi
		if [ "$BBG_BLOCK_RECOVERY" = "1" ]; then
			"${sc[@]}" -e BBG_BLOCK_RECOVERY
		else
			"${sc[@]}" -d BBG_BLOCK_RECOVERY
		fi
	else
		"${sc[@]}" -d BBG -d BBG_BLOCK_BOOT -d BBG_BLOCK_RECOVERY \
			--set-str LSM "landlock,lockdown,yama,loadpin,safesetid,selinux,smack,tomoyo,apparmor,bpf"
	fi
	if [ "$FEAT_UNICODE_BYPASS" = "1" ]; then
		"${sc[@]}" -e UNICODE -d UNICODE_NORMALIZATION_SELFTEST
	fi
	if [ "$FEAT_SUSFS" = "1" ]; then
		"${sc[@]}" -e KSU_SUSFS \
			-e KSU_SUSFS_SUS_PATH -e KSU_SUSFS_SUS_MOUNT -e KSU_SUSFS_SUS_KSTAT \
			-e KSU_SUSFS_SPOOF_UNAME -e KSU_SUSFS_OPEN_REDIRECT -e KSU_SUSFS_SUS_MAP \
			-e KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG \
			-e KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS -e KSU_SUSFS_ENABLE_LOG \
			-e KSU_SUSFS_PRIORITY_UID_FILTER
		case "$mgr" in
			bakasu)
				"${sc[@]}" -e KSU_TRACEPOINT_HOOK -d KSU_MANUAL_HOOK -e KSU_MULTI_MANAGER_SUPPORT
				;;
			finasu)
				"${sc[@]}" -e KSU_HOOK_TRACEPOINT -d KSU_HOOK_SUSFS_INLINE \
					-e KSU_DYNAMIC_MANAGER -e KPROBES -e KALLSYMS_ALL -e EXT4_FS \
					-e HEADERS_INSTALL -e THREAD_INFO_IN_TASK
				;;
			sukisu)
				"${sc[@]}" -e KSU_SUSFS_INLINE_HOOK -e KSU_LSM_SECURITY_HOOKS \
					-d KSU_HACK_ARM64_BRANCH_LINK -d KSU_TAMPER_SYSCALL_TABLE -d KPM
				;;
		esac
	else
		"${sc[@]}" -d KSU_SUSFS -d KSU_SUSFS_SUS_PATH -d KSU_SUSFS_SUS_MOUNT \
			-d KSU_SUSFS_SUS_KSTAT -d KSU_SUSFS_SPOOF_UNAME -d KSU_SUSFS_OPEN_REDIRECT \
			-d KSU_SUSFS_SUS_MAP -d KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG \
			-d KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS -d KSU_SUSFS_ENABLE_LOG \
			-d KSU_SUSFS_PRIORITY_UID_FILTER
		case "$mgr" in
			finasu) "${sc[@]}" -d KSU_HOOK_SUSFS_INLINE ;;
			sukisu) "${sc[@]}" -d KSU_SUSFS_INLINE_HOOK ;;
		esac
	fi
	if [ "$FEAT_DROID_SPACES" = "1" ]; then
		"${sc[@]}" -e NTSYNC -e SYSVIPC -e SYSVIPC_SYSCTL -e POSIX_MQUEUE \
			-e NAMESPACES -e IPC_NS -e UTS_NS -e PID_NS -e NET_NS -e USER_NS \
			-e CGROUPS -e CGROUP_FREEZER -e DEVTMPFS -e OVERLAY_FS \
			-e TMPFS_XATTR -e TMPFS_POSIX_ACL
	else
		"${sc[@]}" -d NTSYNC -d SYSVIPC -d SYSVIPC_SYSCTL -d POSIX_MQUEUE \
			-d IPC_NS -d UTS_NS -d PID_NS -d NET_NS -d USER_NS -d DEVTMPFS
	fi
	if [ "$FEAT_CCM" = "1" ]; then
		"${sc[@]}" -e TCP_CONG_ADVANCED -e TCP_CONG_BBR -d DEFAULT_CUBIC \
			-e DEFAULT_BBR --set-str DEFAULT_TCP_CONG bbr \
			-e NET_SCH_DEFAULT -e NET_SCH_FQ -e NET_SCH_FQ_CODEL -e DEFAULT_FQ \
			-e NET_SCH_CAKE -e NET_SCH_ETS -e NET_SCH_HTB \
			-e NETFILTER_XT_MATCH_ECN -e IP_NF_MATCH_ECN -e IP_NF_TARGET_ECN
	elif [ "${OP13_PERF:-1}" != "1" ]; then
		"${sc[@]}" -e DEFAULT_CUBIC --set-str DEFAULT_TCP_CONG cubic \
			-d DEFAULT_BBR -d TCP_CONG_BBR
	fi
}

features_verify_config() {
	local cfg=$1 mgr
	mgr=$(manager_id)
	if [ "$FEAT_REKERNEL" = "1" ]; then
		grep -q '^CONFIG_REKERNEL_X=y' "$cfg" || features_die "CONFIG_REKERNEL_X did not take"
	fi
	if [ "$FEAT_BBG" = "1" ]; then
		grep -q '^CONFIG_BBG=y' "$cfg" || features_die "CONFIG_BBG did not take"
		grep -q '^CONFIG_LSM=".*baseband_guard' "$cfg" || features_die "CONFIG_LSM lacks baseband_guard"
	fi
	if [ "$FEAT_SUSFS" = "1" ]; then
		grep -q '^CONFIG_KSU_SUSFS=y' "$cfg" || features_die "CONFIG_KSU_SUSFS did not take ($mgr)"
		case "$mgr" in
			bakasu) grep -q '^CONFIG_KSU_MULTI_MANAGER_SUPPORT=y' "$cfg" || features_die "BakaSU multi-manager config did not take" ;;
			finasu) grep -q '^CONFIG_KSU_HOOK_TRACEPOINT=y' "$cfg" || features_die "FinaSU tracepoint hook did not take" ;;
			sukisu) grep -q '^CONFIG_KSU_SUSFS_INLINE_HOOK=y' "$cfg" || features_die "SukiSU inline SUSFS hook did not take" ;;
		esac
	fi
	if [ "$FEAT_CCM" = "1" ]; then
		grep -q '^CONFIG_TCP_CONG_BBR=y' "$cfg" || features_die "CONFIG_TCP_CONG_BBR (BBRv3) did not take"
		grep -q '^CONFIG_DEFAULT_TCP_CONG="bbr"' "$cfg" || features_die "DEFAULT_TCP_CONG=bbr did not take"
	fi
	if [ "$FEAT_DROID_SPACES" = "1" ]; then
		grep -q '^CONFIG_NTSYNC=y' "$cfg" || features_die "CONFIG_NTSYNC did not take"
		grep -q '^CONFIG_SYSVIPC=y' "$cfg" || features_die "CONFIG_SYSVIPC did not take"
	fi
}
