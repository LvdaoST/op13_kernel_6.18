#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

MANAGER=${MANAGER:-${OP13_MANAGER:-official}}
FETCH=${MANAGER_FETCH:-ci}
CACHE=$ROOT/out/manager-apk
ENV_FILE=$ROOT/out/manager-apk.env
mkdir -p "$CACHE"
: > "$ENV_FILE"

commit=$(awk -F '\t' -v id="$MANAGER" '$1 == id { print $3 }' locks/managers.lock)
case "$MANAGER" in
	bakasu) [ -n "${BAKASU_COMMIT:-}" ] && commit=$BAKASU_COMMIT ;;
	sukisu) [ -n "${SUKISU_COMMIT:-}" ] && commit=$SUKISU_COMMIT ;;
	finasu) [ -n "${FINASU_COMMIT:-}" ] && commit=$FINASU_COMMIT ;;
esac

token=${GH_TOKEN:-${GITHUB_TOKEN:-}}
if [ -z "$token" ] && [ -n "${GITHUB_TOKEN_FILE:-}" ] && [ -f "$GITHUB_TOKEN_FILE" ]; then
	token=$(tr -d '\r\n' < "$GITHUB_TOKEN_FILE")
fi
if [ -z "$token" ] && [ -x "/mnt/c/Program Files/GitHub CLI/gh.exe" ]; then
	token=$("/mnt/c/Program Files/GitHub CLI/gh.exe" auth token 2>/dev/null | tr -d '\r\n' || true)
fi
if [ -z "$token" ] && command -v gh >/dev/null 2>&1; then
	token=$(gh auth token 2>/dev/null | tr -d '\r\n' || true)
fi

gh_api() {
	local path=$1
	if [ -n "$token" ]; then
		curl -fsSL --retry 3 -H "Authorization: token $token" \
			-H "Accept: application/vnd.github+json" "https://api.github.com$path"
	else
		curl -fsSL --retry 3 -H "Accept: application/vnd.github+json" "https://api.github.com$path"
	fi
}

download() {
	local url=$1 dest=$2
	mkdir -p "$(dirname "$dest")"
	curl -fsSL --retry 3 --max-time 300 -o "$dest" "$url"
}

resolve_github_actions() {
	local slug=$1 workflow=$2 branch=$3 artifact=$4 wanted=$5 outdir=$6
	local runs run_id archive json apk zip
	runs=$(gh_api "/repos/$slug/actions/workflows/$(basename "$workflow")/runs?branch=$branch&status=success&per_page=100&head_sha=$wanted")
	run_id=$(printf '%s' "$runs" | python3 -c '
import json, sys
wanted = sys.argv[1].lower()
d = json.load(sys.stdin)
for r in d.get("workflow_runs", []):
    if r.get("head_sha", "").lower() == wanted:
        print(r.get("id", ""))
        break
' "$wanted")
	[ -n "$run_id" ] || { echo "prepare_manager_apk: no successful $workflow run for $slug@${wanted:0:12}" >&2; return 1; }
	json=$(gh_api "/repos/$slug/actions/runs/$run_id/artifacts?per_page=100")
	archive=$(printf '%s' "$json" | python3 -c '
import json, sys
want = sys.argv[1]
d = json.load(sys.stdin)
for a in d.get("artifacts", []):
    if a.get("name") == want and not a.get("expired"):
        print(a.get("archive_download_url", ""))
        break
' "$artifact")
	[ -n "$archive" ] || { echo "prepare_manager_apk: artifact $artifact unavailable in run $run_id" >&2; return 1; }
	[ -n "$token" ] || { echo "prepare_manager_apk: GitHub token required to download actions artifacts" >&2; return 1; }
	mkdir -p "$outdir"
	zip=$outdir/${artifact}.zip
	curl -fsSL --retry 3 --max-time 300 -H "Authorization: token $token" -o "$zip" "$archive"
	rm -rf "$outdir/extract"
	mkdir -p "$outdir/extract"
	unzip -q -o "$zip" -d "$outdir/extract"
	apk=$(find "$outdir/extract" -type f -name '*arm64-v8a*.apk' | head -1)
	[ -n "$apk" ] || apk=$(find "$outdir/extract" -type f -name '*.apk' | head -1)
	[ -n "$apk" ] || { echo "prepare_manager_apk: artifact contains no APK" >&2; return 1; }
	cp -f "$apk" "$outdir/$(basename "$apk")"
	printf '%s' "$outdir/$(basename "$apk")"
}

resolve_release_apk() {
	local slug=$1 outdir=$2 json url name
	json=$(gh_api "/repos/$slug/releases/latest")
	read -r url name < <(printf '%s' "$json" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assets = [a for a in d.get("assets", []) if a.get("name", "").endswith(".apk")]
def score(a):
    n = a.get("name", "")
    return (4 if "arm64" in n else 0) + (2 if "release" in n else 0) + 1
if not assets:
    raise SystemExit(1)
a = max(assets, key=score)
print(a.get("browser_download_url", ""), a.get("name", ""))
')
	[ -n "$url" ] || return 1
	mkdir -p "$outdir"
	download "$url" "$outdir/$name"
	printf '%s' "$outdir/$name"
}

APK=
APK_COMMIT=
case "$FETCH" in
	none)
		;;
	local)
		[ -n "${MANAGER_APK:-}" ] && [ -f "$MANAGER_APK" ] \
			|| { echo "prepare_manager_apk: MANAGER_FETCH=local requires MANAGER_APK" >&2; exit 1; }
		APK=$MANAGER_APK
		;;
	ci|release|"")
		if [ -n "${MANAGER_APK_URL:-}" ]; then
			APK=$CACHE/url-$MANAGER-$(basename "$MANAGER_APK_URL")
			download "$MANAGER_APK_URL" "$APK"
		else
			case "$MANAGER" in
				official)
					APK=$(resolve_release_apk tiann/KernelSU "$CACHE/official")
					;;
				bakasu)
					APK=$(resolve_github_actions Baka-SU/BakaSU build-manager.yml main Manager-release "$commit" "$CACHE/bakasu-$commit")
					APK_COMMIT=$commit
					;;
				finasu)
					APK=$(resolve_github_actions LyraVoid/FinaSU build-manager.yml master manager "$commit" "$CACHE/finasu-$commit")
					APK_COMMIT=$commit
					;;
				sukisu)
					mkdir -p "$CACHE/sukisu"
					json=$(curl -fsSL --retry 3 "https://codeberg.org/api/v1/repos/zako_nya/SukiSU/releases/tags/manager-ci")
					read -r release_commit url name < <(printf '%s' "$json" | python3 -c '
import json, re, sys
d = json.load(sys.stdin)
b = d.get("body", "")
m = re.search(r"Commit:\s*`([0-9a-fA-F]{40})`", b)
assets = []
for a in d.get("assets", []):
    n = a.get("name", "")
    if n.endswith("-arm64-v8a-release.apk"):
        assets.append((n, a.get("browser_download_url", "")))
if not m or not assets:
    raise SystemExit(1)
n, u = max(assets)
print(m.group(1).lower(), u, n)
')
					APK_COMMIT=$release_commit
					download "$url" "$CACHE/sukisu/$name"
					APK=$CACHE/sukisu/$name
					;;
				*) echo "prepare_manager_apk: unknown manager: $MANAGER" >&2; exit 1 ;;
			esac
		fi
		;;
	*) echo "prepare_manager_apk: unknown MANAGER_FETCH=$FETCH" >&2; exit 1 ;;
esac

MANAGER_SIG_SIZE=
MANAGER_SIG_HASH=
if [ -n "$APK" ]; then
	[ -f "$APK" ] || { echo "prepare_manager_apk: APK missing: $APK" >&2; exit 1; }
	if [ -n "${MANAGER_VERSION_OVERRIDE:-}" ]; then
		case "$MANAGER" in
			bakasu|finasu) ;;
			*) echo "prepare_manager_apk: MANAGER_VERSION_OVERRIDE is only supported for bakasu/finasu" >&2; exit 1 ;;
		esac
		if printf '%s' "$MANAGER_VERSION_OVERRIDE" | LC_ALL=C grep -q '[^ -~]'; then
			echo "prepare_manager_apk: MANAGER_VERSION_OVERRIDE must be visible ASCII" >&2
			exit 1
		fi
		[ "${#MANAGER_VERSION_OVERRIDE}" -le 40 ] \
			|| { echo "prepare_manager_apk: MANAGER_VERSION_OVERRIDE is longer than 40 characters" >&2; exit 1; }
		command -v apksigner >/dev/null 2>&1 || { echo "prepare_manager_apk: apksigner is required" >&2; exit 1; }
		command -v keytool >/dev/null 2>&1 || { echo "prepare_manager_apk: keytool is required" >&2; exit 1; }
		if [ -z "${MANAGER_KEYSTORE:-}" ]; then
			MANAGER_KEYSTORE=$ROOT/out/manager-signing/$MANAGER.jks
			MANAGER_KEYSTORE_PASS=${MANAGER_KEYSTORE_PASS:-android}
			MANAGER_KEY_ALIAS=${MANAGER_KEY_ALIAS:-key0}
			MANAGER_KEY_PASS=${MANAGER_KEY_PASS:-android}
		fi
		[ -n "${MANAGER_KEYSTORE_PASS:-}" ] && [ -n "${MANAGER_KEY_ALIAS:-}" ] && [ -n "${MANAGER_KEY_PASS:-}" ] \
			|| { echo "prepare_manager_apk: MANAGER_KEYSTORE requires pass, alias and key pass" >&2; exit 1; }
		safe=$(printf '%s' "$MANAGER_VERSION_OVERRIDE" | tr ' /' '__')
		out=$CACHE/${MANAGER}_${safe}_$(date +%Y%m%d-%H%M%S).apk
		python3 "$ROOT/scripts/manager-apk.py" reversion \
			--in "$APK" --out "$out" \
			--version-name "$MANAGER_VERSION_OVERRIDE" \
			--manager "$MANAGER" \
			--keystore "$MANAGER_KEYSTORE" \
			--keystore-pass "$MANAGER_KEYSTORE_PASS" \
			--key-alias "$MANAGER_KEY_ALIAS" \
			--key-pass "$MANAGER_KEY_PASS"
		APK=$out
	fi
	sig=$(python3 "$ROOT/scripts/manager-apk.py" inspect --apk "$APK")
	MANAGER_SIG_SIZE=$(printf '%s\n' "$sig" | sed -n 's/^SIZE=//p')
	MANAGER_SIG_HASH=$(printf '%s\n' "$sig" | sed -n 's/^SHA256=//p')
	[ -n "$MANAGER_SIG_SIZE" ] && [ -n "$MANAGER_SIG_HASH" ] \
		|| { echo "prepare_manager_apk: failed to inspect APK signature" >&2; exit 1; }
fi

{
	printf 'MANAGER_APK=%q\n' "${APK:-}"
	printf 'MANAGER_APK_COMMIT=%q\n' "${APK_COMMIT:-}"
	printf 'MANAGER_SIG_SIZE=%q\n' "${MANAGER_SIG_SIZE:-}"
	printf 'MANAGER_SIG_HASH=%q\n' "${MANAGER_SIG_HASH:-}"
	printf 'KSU_FULL_NAME_FORMAT=%q\n' "${KSU_FULL_NAME_FORMAT:-}"
	printf 'KSU_VERSION_FULL=%q\n' "${KSU_VERSION_FULL:-}"
	printf 'MANAGER_KEYSTORE=%q\n' "${MANAGER_KEYSTORE:-}"
	printf 'MANAGER_KEYSTORE_PASS=%q\n' "${MANAGER_KEYSTORE_PASS:-}"
	printf 'MANAGER_KEY_ALIAS=%q\n' "${MANAGER_KEY_ALIAS:-}"
	printf 'MANAGER_KEY_PASS=%q\n' "${MANAGER_KEY_PASS:-}"
} > "$ENV_FILE"

if [ -n "${MANAGER_VERSION_OVERRIDE:-}" ]; then
	case "$MANAGER" in
		bakasu)
			if [ -z "${KSU_FULL_NAME_FORMAT:-}" ]; then
				printf 'KSU_FULL_NAME_FORMAT=%q\n' "$MANAGER_VERSION_OVERRIDE" >> "$ENV_FILE"
			fi ;;
		finasu)
			if [ -z "${KSU_VERSION_FULL:-}" ]; then
				printf 'KSU_VERSION_FULL=%q\n' "$MANAGER_VERSION_OVERRIDE" >> "$ENV_FILE"
			fi ;;
	esac
fi

echo "manager APK: ${APK:-not bundled}"
[ -n "${MANAGER_SIG_SIZE:-}" ] && echo "manager signature: $MANAGER_SIG_SIZE/$MANAGER_SIG_HASH"
