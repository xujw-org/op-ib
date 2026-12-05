#!/usr/bin/env bash
set -euo pipefail

UPSTREAM="${1:-openwrt}"
REQ="${2:-}"
TARGET="${3:-}"
DEFAULT_SERIES="25.12"

die() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}

case "$UPSTREAM" in
	openwrt)
		BASE_URL="${OPENWRT_MIRROR:-https://downloads.openwrt.org}"
		GIT_URL="https://github.com/openwrt/openwrt.git"
		;;
	immortalwrt)
		BASE_URL="${IMMORTALWRT_MIRROR:-https://downloads.immortalwrt.org}"
		GIT_URL="https://github.com/immortalwrt/immortalwrt.git"
		;;
	istoreos)
		if [ -n "$TARGET" ] && [ "$TARGET" != "x86" ]; then
			die "iStoreOS ImageBuilder is x86 only (got target: ${TARGET})"
		fi
		if [ -n "$REQ" ] && ! [[ "$REQ" =~ ^[a-zA-Z0-9._-]+$ ]]; then
			die "Invalid version format: ${REQ}"
		fi
		printf '%s\n' "snapshot"
		exit 0
		;;
	*)
		die "Unsupported upstream: ${UPSTREAM} (expected: openwrt, immortalwrt, istoreos)"
		;;
esac

BASE_URL="${BASE_URL%/}"

if [ -n "$REQ" ] && ! [[ "$REQ" =~ ^[a-zA-Z0-9._-]+$ ]]; then
	die "Invalid version format: ${REQ}"
fi

RAW_REQ="$REQ"
if [ -z "$REQ" ] || [ "$REQ" = "latest" ]; then
	REQ="$DEFAULT_SERIES"
fi

source_kind=""
versions=""

# 1. Structured metadata (.versions.json)
json_body="$(curl -fsSL --connect-timeout 10 --max-time 25 --retry 3 "${BASE_URL}/.versions.json" 2>/dev/null || true)"
if [ -n "$json_body" ]; then
	if command -v jq >/dev/null 2>&1; then
		versions="$(printf '%s\n' "$json_body" | jq -r '.versions_list[]?' 2>/dev/null || true)"
	else
		versions="$(printf '%s\n' "$json_body" | grep -oE '"[0-9]+\.[0-9]+\.[0-9]+(-rc[0-9]+)?"' | tr -d '"' || true)"
	fi
	[ -n "$versions" ] && source_kind="json"
fi

# 2. Fallback: HTML directory listing
if [ -z "$versions" ]; then
	versions="$(curl -fsSL --connect-timeout 10 --max-time 25 --retry 3 "${BASE_URL}/releases/" 2>/dev/null | \
		grep -oE 'href="[0-9]+\.[0-9]+\.[0-9]+(-rc[0-9]+)?/"' | \
		sed 's/href="//;s/\///;s/"//' || true)"
	[ -n "$versions" ] && source_kind="html"
fi

# 3. Fallback: upstream git tags
if [ -z "$versions" ]; then
	versions="$(GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME=15 \
		git ls-remote --tags --refs "$GIT_URL" 2>/dev/null | \
		awk -F'/' '{print $NF}' | sed 's/^v//' | \
		grep -E '^[0-9]+\.[0-9]+\.[0-9]+(-rc[0-9]+)?$' || true)"
	[ -n "$versions" ] && source_kind="git"
fi

[ -n "$versions" ] || die "Unable to query upstream ${UPSTREAM} versions from ${BASE_URL} or ${GIT_URL}"

candidates=""
if printf '%s\n' "$versions" | grep -qxF -- "$REQ"; then
	candidates="$REQ"
else
	escaped_req="${REQ//./\\.}"
	stable_matches="$(printf '%s\n' "$versions" | grep -E "^${escaped_req}\.[0-9]+$" | sort -V -r || true)"
	rc_matches="$(printf '%s\n' "$versions" | grep -E "^${escaped_req}(\.[0-9]+)?-rc[0-9]+$" | sort -V -r || true)"
	if [ -n "$stable_matches" ] && [ -n "$rc_matches" ]; then
		candidates="${stable_matches}"$'\n'"${rc_matches}"
	elif [ -n "$stable_matches" ]; then
		candidates="$stable_matches"
	else
		candidates="$rc_matches"
	fi
fi

[ -n "$candidates" ] || die "No matching ${UPSTREAM} release found for '${RAW_REQ:-latest}'"

selected=""
first_candidate=""
while IFS= read -r cand; do
	[ -n "$cand" ] || continue
	[ -n "$first_candidate" ] || first_candidate="$cand"
	if curl -fsSI --connect-timeout 10 --max-time 20 "${BASE_URL}/releases/${cand}/" >/dev/null 2>&1; then
		selected="$cand"
		break
	fi
done <<< "$candidates"

if [ -z "$selected" ]; then
	if [ "$source_kind" = "json" ] || [ "$source_kind" = "html" ]; then
		selected="$first_candidate"
	else
		die "Resolved ${UPSTREAM} tag(s) not yet published at ${BASE_URL}/releases/"
	fi
fi

# Enforce OpenWrt 25.x+ APK compatibility boundary (reject opkg-era 24.10 and older).
if [[ "$selected" =~ ^([0-9]+)\. ]] && (( BASH_REMATCH[1] < 25 )); then
	die "${UPSTREAM} ${selected} uses opkg; op-ib requires 25.x+ (APK package manager)"
fi

printf '%s\n' "$selected"
