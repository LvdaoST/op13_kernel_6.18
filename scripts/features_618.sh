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
	echo "  FEAT_BBG=1             supported (Baseband-guard LSM)"
	echo "  FEAT_DROID_SPACES=1    supported (NTSYNC is in Linux 6.18)"
	echo "  FEAT_NETFILTER=1       supported (config_gki NF_SW)"
	echo "  FEAT_CCM=1             supported with OP13_PERF=1 (BBRv3)"
	echo "  FEAT_SUSFS=1           supported (6.12 patch ported to 6.18.70)"
	echo "  KPM_MODE=KPN|KPM       supported by memory_features.sh"
}

features_die() {
	echo "features_618: $*" >&2
	exit 1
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
	[ -f "$patch_file" ] || return 0
	if (cd "$root" && patch -p1 -F 3 --forward --dry-run --reverse < "$patch_file" >/dev/null 2>&1); then
		(cd "$root" && patch -p1 -F 3 --reverse < "$patch_file" >/dev/null)
		echo "$label: reverted"
	fi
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

features_prepare() {
	local src=$1
	[ -d "$src" ] || features_die "kernel source missing: $src"

	if [ "$FEAT_SUSFS" = "1" ]; then
		feature_patch "$ROOT/src/KernelSU-LKM" "$ROOT/patches/ksu_susfs_6.18.patch" "KernelSU SUSFS"
		feature_patch "$src" "$ROOT/patches/susfs_6.18.patch" "SUSFS"
	else
		feature_unpatch "$src" "$ROOT/patches/susfs_6.18.patch" "SUSFS"
		feature_unpatch "$ROOT/src/KernelSU-LKM" "$ROOT/patches/ksu_susfs_6.18.patch" "KernelSU SUSFS"
	fi
	if [ "$FEAT_UNICODE_BYPASS" = "1" ]; then
		feature_patch "$src" "$ROOT/patches/unicode_6.1+.patch" "Unicode bypass"
	elif (cd "$src" && patch -p1 -F 3 --forward --dry-run --reverse < "$ROOT/patches/unicode_6.1+.patch" >/dev/null 2>&1); then
		(cd "$src" && patch -p1 -F 3 --reverse < "$ROOT/patches/unicode_6.1+.patch" >/dev/null)
		echo "Unicode bypass: reverted"
	fi
	if [ "$FEAT_REKERNEL" = "1" ]; then
		feature_rekernel "$src"
	fi
	if [ "$FEAT_BBG" = "1" ]; then
		feature_bbg "$src"
	fi
}

features_apply_config() {
	local src=$1 cfg=$2
	local sc="$src/scripts/config --file $cfg"

	if [ "$FEAT_REKERNEL" = "1" ]; then
		$sc -e REKERNEL_X
	fi
	if [ "$FEAT_BBG" = "1" ]; then
		$sc -e BBG -d BBG_BLOCK_BOOT -d BBG_BLOCK_RECOVERY \
			--set-str LSM "landlock,lockdown,yama,loadpin,safesetid,selinux,smack,tomoyo,apparmor,bpf,baseband_guard"
	else
		$sc -d BBG
	fi
	if [ "$FEAT_UNICODE_BYPASS" = "1" ]; then
		$sc -e UNICODE -d UNICODE_NORMALIZATION_SELFTEST
	fi
	if [ "$FEAT_SUSFS" = "1" ]; then
		$sc -e KSU_SUSFS
	fi
	if [ "$FEAT_DROID_SPACES" = "1" ]; then
		$sc -e NTSYNC -e SYSVIPC -e SYSVIPC_SYSCTL -e POSIX_MQUEUE \
			-e NAMESPACES -e IPC_NS -e UTS_NS -e PID_NS -e NET_NS -e USER_NS \
			-e CGROUPS -e CGROUP_FREEZER -e DEVTMPFS -e OVERLAY_FS \
			-e TMPFS_XATTR -e TMPFS_POSIX_ACL
	fi
	if [ "$FEAT_CCM" = "1" ] && [ "${OP13_PERF:-1}" != "1" ]; then
		features_die "FEAT_CCM=1 currently requires OP13_PERF=1"
	fi
}
