#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
MODE=${KPM_MODE:-N/A}
DEFAULT_TOOLS=/mnt/d/oneplus13-baka/release/patches

kpm_apply() {
	local in=$1 out=$2 tools=$3 work
	work=$(mktemp -d)
	cp -f "$in" "$work/Image"
	cp -f "$tools/patch_linux" "$work/patch_linux"
	chmod +x "$work/patch_linux"
	set +e
	(cd "$work" && ./patch_linux) >"$work/patch.log" 2>&1
	local rc=$?
	set -e
	if [ "$rc" -ne 0 ] || [ ! -s "$work/oImage" ]; then
		echo "kpatch: KPM patch_linux failed (rc=$rc)" >&2
		tail -20 "$work/patch.log" >&2 || true
		rm -rf "$work"
		return 1
	fi
	mv -f "$work/oImage" "$out"
	rm -rf "$work"
}

kpn_apply() {
	local in=$1 out=$2 tools=$3 kptools kpimg listed
	kptools=$tools/kptools-linux
	kpimg=$tools/kpimg-linux
	[ -f "$kptools" ] && [ -f "$kpimg" ] || {
		echo "kpatch: kptools-linux or kpimg-linux missing" >&2
		return 1
	}
	chmod +x "$kptools" 2>/dev/null || true
	listed=$("$kptools" -l -i "$in" 2>&1 || true)
	case "$listed" in
		*patched=true*)
			cp -f "$in" "$out"
			return 0 ;;
	esac
	set +e
	"$kptools" -p -i "$in" -k "$kpimg" -o "$out" >"$ROOT/out/kpatch-kpn.log" 2>&1
	local rc=$?
	set -e
	if [ "$rc" -ne 0 ] || [ ! -s "$out" ]; then
		echo "kpatch: KPN failed (rc=$rc)" >&2
		tail -20 "$ROOT/out/kpatch-kpn.log" >&2 || true
		rm -f "$out"
		return 1
	fi
}

case "$MODE" in
	N/A|""|none|0) exit 0 ;;
	KPM)
		tools=${KPM_TOOLS_DIR:-$DEFAULT_TOOLS/kpm}
		kpm_apply "${1:?input Image}" "${2:?output Image}" "$tools"
		;;
	KPN)
		tools=${KPN_TOOLS_DIR:-$DEFAULT_TOOLS/kpn}
		kpn_apply "${1:?input Image}" "${2:?output Image}" "$tools"
		;;
	*)
		echo "kpatch: unsupported KPM_MODE=$MODE" >&2
		exit 2 ;;
esac
