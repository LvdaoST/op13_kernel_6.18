#!/bin/bash
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
MANAGER=${1:-${MANAGER:-${OP13_MANAGER:-official}}}
LOCK=$ROOT/locks/managers.lock

line=$(awk -F '\t' -v id="$MANAGER" '$1 == id { print; found = 1 } END { exit found ? 0 : 1 }' "$LOCK") \
	|| { echo "fetch_manager: unknown manager: $MANAGER" >&2; exit 2; }
url=$(printf '%s\n' "$line" | cut -f2)
rev=$(printf '%s\n' "$line" | cut -f3)
case "$MANAGER" in
	bakasu) [ -n "${BAKASU_COMMIT:-}" ] && rev=$BAKASU_COMMIT ;;
	sukisu) [ -n "${SUKISU_COMMIT:-}" ] && rev=$SUKISU_COMMIT ;;
	finasu) [ -n "${FINASU_COMMIT:-}" ] && rev=$FINASU_COMMIT ;;
esac

if [ "$MANAGER" = official ]; then
	path=$ROOT/src/KernelSU-LKM
else
	path=$ROOT/src/manager-$MANAGER
fi

if [ "$(git -C "$path" rev-parse -q --verify HEAD 2>/dev/null)" = "$rev" ]; then
	echo "manager/$MANAGER: present ($(git -C "$path" rev-parse --short HEAD))"
	exit 0
fi

rm -rf "$path"
git clone -q --no-checkout "$url" "$path"
git -C "$path" fetch -q --tags origin
git -C "$path" fetch -q --filter=blob:none origin "$rev" 2>/dev/null || true
git -C "$path" -c advice.detachedHead=false checkout -q "$rev"
[ "$(git -C "$path" rev-parse HEAD)" = "$rev" ] \
	|| { echo "fetch_manager: got $(git -C "$path" rev-parse HEAD), not $rev" >&2; exit 1; }
echo "manager/$MANAGER: $(git -C "$path" rev-parse --short HEAD)"
