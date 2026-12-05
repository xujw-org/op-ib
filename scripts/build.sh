#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

PINNED_FEED_KEY_SHA256="fa7fa987fead9e3c8657108e2da1c25c4be8daab711035f499c361107d26a03c"
REQUIRED_PACKAGES=("luci" "dnsmasq-full" "ethtool" "kmod-fs-f2fs" "f2fsck")
MAX_SKIP_ROUNDS=5
MAX_SINGLE_ROUND_SKIPS=8
MAX_DOWNLOAD_RETRIES=3

log() {
	printf '[%s] %s\n' "$(date +'%T')" "$*"
}

die() {
	printf '[%s] ERROR: %s\n' "$(date +'%T')" "$*" >&2
	exit 1
}

usage() {
	cat <<EOF
Usage:
  $0 [OPTIONS] <TARGET> <SUBTARGET> <PROFILE> <PACKAGES_PROFILE> [VERSION] [UPSTREAM]
  $0 --clean

Options:
  -n, --dry-run, --print-config  Resolve version and print final build config/packages without building
  -c, --clean                    Clean build cache & artifacts (alone: clean all; with target: clean target first)
  -f, --feature <name>           Enable optional feature from profiles/features/<name>.list (repeatable)
  -h, --help                     Show this help message

Environment variables:
  FEATURES          Comma/space-separated feature list (e.g. "usb-tethering,no-igpu")
  EXTRA_PACKAGES    Space-separated extra package tokens (e.g. "htop -luci-app-upnp")
  ROOTFS_PARTSIZE   Override rootfs partition size in MiB (default from profiles/targets.json)
  BUILD_DATE        Override YYYY-MM-DD build date stamp
  IB_CACHE_DIR      Directory for caching downloaded ImageBuilder archives
  OPENWRT_MIRROR / IMMORTALWRT_MIRROR / ISTOREOS_MIRROR
EOF
}

# Pure helper functions (sourceable for unit tests with OPIB_BUILD_SOURCE_ONLY=1)
load_packages() {
	local file="$1"
	[ -f "$file" ] || die "Package profile not found: $file"
	awk '
		{
			sub(/\r$/, "")
			sub(/#.*/, "")
			n = split($0, toks, /[[:space:]]+/)
			for (i = 1; i <= n; i++) {
				t = toks[i]
				if (t != "" && !seen[t]++) {
					out = (out == "" ? t : out " " t)
				}
			}
		}
		END {
			if (out != "") print out
		}
	' "$file"
}

# Merge package tokens with override semantics:
#   - "-foo" removes any earlier "foo" and appends "-foo"
#   - "foo" removes any earlier "-foo" and appends "foo"
merge_package_tokens() {
	local tok opposite
	local -a next=()
	local existing
	for tok in "$@"; do
		[ -n "$tok" ] || continue
		if [[ "$tok" == -* ]]; then
			opposite="${tok#-}"
		else
			opposite="-${tok}"
		fi
		next=()
		for existing in "${PKG_LIST[@]}"; do
			if [ "$existing" != "$tok" ] && [ "$existing" != "$opposite" ]; then
				next+=("$existing")
			fi
		done
		next+=("$tok")
		PKG_LIST=("${next[@]}")
	done
}

disable_config_opt() {
	local cfg="$1"
	local opt="$2"
	local tmp="${cfg}.tmp.$$"
	awk -v opt="$opt" '
		$0 ~ ("^" opt "=y$") || $0 ~ ("^# " opt " is not set$") {
			if (!done) {
				print "# " opt " is not set"
				done = 1
			}
			next
		}
		{ print }
		END {
			if (!done) print "# " opt " is not set"
		}
	' "$cfg" > "$tmp"
	mv -f "$tmp" "$cfg"
}

download_failure_in_log() {
	local log_file="$1"
	grep -qiE 'temporary error|network error|TLS handshake|SSL error|DNS lookup|Connection (timed out|reset by peer|refused)|timed out|bad gateway|service unavailable|gateway timeout|HTTP/[12](\.[01])? (408|429|5[0-9][0-9])|UNTRUSTED signature|unexpected end of file|truncated|wget: exited with error|wget returned [0-9]+' "$log_file"
}

# Parse APK v3 "ERROR: unable to select packages:" blocks.
# Emits tagged lines: "missing <pkg>" or "conflict <pkg>".
parse_apk_solver_failures() {
	local log_file="$1"
	awk '
		function is_core(p) {
			return (p == "" || p == "kernel" || p == "libc" || p == "base-files")
		}
		function emit(kind, pkg) {
			if (!is_core(pkg) && !seen[kind ":" pkg]++) {
				print kind " " pkg
			}
		}
		function extract_world(line, kind,   s, tok) {
			s = line
			while (match(s, /world\[[^]]+\]/)) {
				tok = substr(s, RSTART + 6, RLENGTH - 7)
				sub(/[=<>~!].*$/, "", tok)
				emit(kind, tok)
				s = substr(s, RSTART + RLENGTH)
			}
		}
		/ERROR: unable to select packages:/ {
			in_err = 1
			block_kind = ""
			in_breaks = 0
			next
		}
		!in_err { next }
		{
			if (kernel_abi == "" && match($0, /\[kernel=[0-9]+(\.[0-9]+)+~/)) {
				abi = substr($0, RSTART + 8, RLENGTH - 9)
				kernel_abi = abi
				kernel_abi_re = abi
				gsub(/\./, "\\.", kernel_abi_re)
			}
			if ($0 ~ /^[[:space:]]+[^[:space:]]+ \(no such package\):[[:space:]]*$/) {
				pkg = $1
				block_kind = "missing"
				in_breaks = 0
				emit("missing", pkg)
				next
			}
			if ($0 ~ /^  [^[:space:]]+:[[:space:]]*$/ && $0 !~ /required by:|breaks:|satisfies:/) {
				hdr = $1
				sub(/:$/, "", hdr)
				block_kind = "conflict"
				in_breaks = 0
				headers[++nh] = hdr
				next
			}
			if ($0 ~ /breaks:/) {
				in_breaks = 1
				if (block_kind == "") block_kind = "conflict"
			} else if ($0 ~ /satisfies:|required by:/) {
				in_breaks = 0
			}
			if (index($0, "world[") > 0) {
				extract_world($0, (block_kind != "" ? block_kind : "conflict"))
			}
			if (in_breaks) {
				n = split($0, toks, /[[:space:]]+/)
				for (i = 1; i <= n; i++) {
					t = toks[i]
					sub(/\[.*$/, "", t)
					if (t ~ /^(kmod-|vmlinux-btf)/) {
						break_toks[++nb] = t
					}
				}
			}
		}
		END {
			if (kernel_abi_re != "") {
				for (i = 1; i <= nh; i++) {
					base = headers[i]
					if (base ~ ("-" kernel_abi_re)) {
						sub("-" kernel_abi_re ".*$", "", base)
						if (base ~ /^kmod-/ || base == "vmlinux-btf") {
							emit("conflict", base)
						}
					}
				}
				for (i = 1; i <= nb; i++) {
					base = break_toks[i]
					if (base ~ ("-" kernel_abi_re)) {
						sub("-" kernel_abi_re ".*$", "", base)
						if (base ~ /^kmod-/ || base == "vmlinux-btf") {
							emit("conflict", base)
						}
					}
				}
			}
		}
	' "$log_file"
}

lookup_target_meta() {
	local targets_file="$1"
	local target="$2"
	local subtarget="$3"
	local profile="$4"
	local upstream="$5"
	local py_bin=""

	if command -v jq >/dev/null 2>&1; then
		jq -r \
			--arg t "$target" \
			--arg s "$subtarget" \
			--arg p "$profile" \
			--arg u "$upstream" \
			'
			map(select(.target == $t and .subtarget == $s and .profile == $p)) |
			if length == 0 then
				empty
			else
				.[0] |
				[
					.arch,
					.platform_label,
					(.default_partsize | tostring),
					.image_glob,
					((.upstreams | index($u)) != null | tostring)
				] | join("\t")
			end
			' "$targets_file"
		return 0
	fi

	if python3 -c 'import json' >/dev/null 2>&1; then
		py_bin="python3"
	elif python -c 'import json' >/dev/null 2>&1; then
		py_bin="python"
	else
		die "Either jq or python3 is required to read ${targets_file}"
	fi

	"$py_bin" -c '
import json, sys
target, subtarget, profile, upstream = sys.argv[1:5]
entries = json.load(sys.stdin)
for item in entries:
    if item["target"] == target and item["subtarget"] == subtarget and item["profile"] == profile:
        supported = "true" if upstream in item.get("upstreams", []) else "false"
        print("\t".join([
            str(item["arch"]),
            str(item["platform_label"]),
            str(item["default_partsize"]),
            str(item["image_glob"]),
            supported,
        ]))
        break
' "$target" "$subtarget" "$profile" "$upstream" < "$targets_file"
}

if [ "${OPIB_BUILD_SOURCE_ONLY:-0}" = "1" ]; then
	if [ "${BASH_SOURCE[0]}" != "$0" ]; then
		return 0
	fi
	exit 0
fi

DRY_RUN=0
DO_CLEAN=0
CLI_FEATURES=()
POSITIONAL=()

while [ "$#" -gt 0 ]; do
	case "$1" in
		-n|--dry-run|--print-config)
			DRY_RUN=1
			;;
		-c|--clean)
			DO_CLEAN=1
			;;
		-f|--feature)
			[ "$#" -ge 2 ] || die "Option $1 requires a feature name"
			CLI_FEATURES+=("$2")
			shift
			;;
		--feature=*)
			CLI_FEATURES+=("${1#--feature=}")
			;;
		-h|--help)
			usage
			exit 0
			;;
		--)
			shift
			while [ "$#" -gt 0 ]; do
				POSITIONAL+=("$1")
				shift
			done
			break
			;;
		-*)
			die "Unknown option: $1 (use --help for usage)"
			;;
		*)
			POSITIONAL+=("$1")
			;;
	esac
	shift
done

if [ "$DO_CLEAN" -eq 1 ] && [ "${#POSITIONAL[@]}" -eq 0 ]; then
	log "Cleaning all local build directories and artifacts..."
	rm -rf "${ROOT_DIR}"/build_* "${ROOT_DIR}/artifact"
	log "Clean complete."
	exit 0
fi

TARGET="${POSITIONAL[0]:-}"
SUBTARGET="${POSITIONAL[1]:-}"
PROFILE="${POSITIONAL[2]:-}"
PACKAGES_PROFILE="${POSITIONAL[3]:-}"
VERSION="${POSITIONAL[4]:-}"
UPSTREAM="${POSITIONAL[5]:-openwrt}"

if [ -z "$TARGET" ] || [ -z "$SUBTARGET" ] || [ -z "$PROFILE" ] || [ -z "$PACKAGES_PROFILE" ]; then
	usage >&2
	exit 1
fi

case "$UPSTREAM" in
	openwrt)
		UPSTREAM_URL="${OPENWRT_MIRROR:-https://downloads.openwrt.org}"
		;;
	immortalwrt)
		UPSTREAM_URL="${IMMORTALWRT_MIRROR:-https://downloads.immortalwrt.org}"
		;;
	istoreos)
		UPSTREAM_URL="${ISTOREOS_MIRROR:-https://fw20.koolcenter.com}"
		;;
	*)
		die "Unsupported upstream: ${UPSTREAM} (expected: openwrt, immortalwrt, istoreos)"
		;;
esac
UPSTREAM_URL="${UPSTREAM_URL%/}"

TARGETS_FILE="${ROOT_DIR}/profiles/targets.json"
[ -f "$TARGETS_FILE" ] || die "Target metadata file not found: ${TARGETS_FILE}"

meta_row="$(lookup_target_meta "$TARGETS_FILE" "$TARGET" "$SUBTARGET" "$PROFILE" "$UPSTREAM")"
[ -n "$meta_row" ] || die "Target/profile not defined in profiles/targets.json: ${TARGET}/${SUBTARGET} (${PROFILE})"

IFS=$'\t' read -r ARCH PLATFORM_LABEL DEFAULT_PARTSIZE MATCH_PATTERN UPSTREAM_SUPPORTED <<< "$meta_row"
[ "$UPSTREAM_SUPPORTED" = "true" ] || die "Upstream '${UPSTREAM}' is not supported for ${TARGET}/${SUBTARGET} (${PROFILE})"

COMMON_PKG_FILE="${ROOT_DIR}/profiles/packages.common"
TARGET_PKG_FILE="${ROOT_DIR}/profiles/${PACKAGES_PROFILE}"
UPSTREAM_PKG_FILE="${ROOT_DIR}/profiles/upstream.${UPSTREAM}"
FEED_KEY_SRC="${ROOT_DIR}/files/etc/apk/keys/custom-feed.rsa.pub"

[ -f "$COMMON_PKG_FILE" ] || die "Package profile not found: ${COMMON_PKG_FILE}"
[ -f "$TARGET_PKG_FILE" ] || die "Package profile not found: ${TARGET_PKG_FILE}"
[ -f "$FEED_KEY_SRC" ] || die "Pinned feed signing key not found: ${FEED_KEY_SRC}"

# Collect optional features from FEATURES env var and --feature flags
ENABLED_FEATURES=()
if [ -n "${FEATURES:-}" ]; then
	raw_feats="${FEATURES//,/ }"
	read -r -a env_feats <<< "$raw_feats"
	for feat in "${env_feats[@]}"; do
		[ -n "$feat" ] && ENABLED_FEATURES+=("$feat")
	done
fi
for feat in "${CLI_FEATURES[@]}"; do
	[ -n "$feat" ] && ENABLED_FEATURES+=("$feat")
done

for feat in "${ENABLED_FEATURES[@]}"; do
	feat_file="${ROOT_DIR}/profiles/features/${feat}.list"
	[ -f "$feat_file" ] || die "Feature list not found: ${feat_file}"
done

ROOTFS_PARTSIZE="${ROOTFS_PARTSIZE:-$DEFAULT_PARTSIZE}"
[[ "$ROOTFS_PARTSIZE" =~ ^[0-9]+$ ]] || die "Invalid ROOTFS_PARTSIZE: ${ROOTFS_PARTSIZE}"

# Compose declarative package list: common -> target -> upstream -> features -> EXTRA_PACKAGES
PKG_LIST=()
append_profile_file() {
	local pfile="$1"
	local raw
	raw="$(load_packages "$pfile")"
	if [ -n "$raw" ]; then
		local -a toks=()
		read -r -a toks <<< "$raw"
		merge_package_tokens "${toks[@]}"
	fi
}

append_profile_file "$COMMON_PKG_FILE"
append_profile_file "$TARGET_PKG_FILE"
[ -f "$UPSTREAM_PKG_FILE" ] && append_profile_file "$UPSTREAM_PKG_FILE"

for feat in "${ENABLED_FEATURES[@]}"; do
	append_profile_file "${ROOT_DIR}/profiles/features/${feat}.list"
done

if [ -n "${EXTRA_PACKAGES:-}" ]; then
	read -r -a extra_tokens <<< "$EXTRA_PACKAGES"
	merge_package_tokens "${extra_tokens[@]}"
fi

VERSION="$("${SCRIPT_DIR}/resolve-version.sh" "$UPSTREAM" "$VERSION" "$TARGET")"
BUILD_DATE="${BUILD_DATE:-$(date -u +%Y-%m-%d)}"
OPIB_REVISION="$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null || echo 'unknown')"

# Share ImageBuilder & dl/ cache across profiles of the same upstream/version/target/subtarget
IB_ROOT_DIR="${ROOT_DIR}/build_${UPSTREAM}_${VERSION}_${TARGET}_${SUBTARGET}"
PROFILE_WORK_DIR="${IB_ROOT_DIR}/work_${PROFILE}"
OUTPUT_DIR="${ROOT_DIR}/artifact"

if [ "$UPSTREAM" = "istoreos" ]; then
	IB_NAME="istoreos-imagebuilder-x86-64.Linux-x86_64"
	IB_URL="${UPSTREAM_URL}/iStoreOS/ib/x86_64/${IB_NAME}.tar.zst"
else
	IB_NAME="${UPSTREAM}-imagebuilder-${VERSION}-${TARGET}-${SUBTARGET}.Linux-x86_64"
	IB_URL="${UPSTREAM_URL}/releases/${VERSION}/targets/${TARGET}/${SUBTARGET}/${IB_NAME}.tar.zst"
fi
IB_DIR="${IB_ROOT_DIR}/${IB_NAME}"

if [ "$DRY_RUN" -eq 1 ]; then
	cat <<EOF
=== op-ib dry-run configuration ===
UPSTREAM         : ${UPSTREAM}
VERSION          : ${VERSION}
TARGET/SUBTARGET : ${TARGET}/${SUBTARGET}
ARCH             : ${ARCH}
PROFILE          : ${PROFILE} (${PLATFORM_LABEL})
REVISION         : ${OPIB_REVISION}
BUILD_DATE       : ${BUILD_DATE}
ROOTFS_PARTSIZE  : ${ROOTFS_PARTSIZE} MiB
IMAGE_GLOB       : ${MATCH_PATTERN}
IB_URL           : ${IB_URL}
IB_ROOT_DIR      : ${IB_ROOT_DIR}
FEATURES         : ${ENABLED_FEATURES[*]:-(none)}
EXTRA_PACKAGES   : ${EXTRA_PACKAGES:-(none)}
PACKAGE_COUNT    : ${#PKG_LIST[@]}
PACKAGES         : ${PKG_LIST[*]}
EOF
	exit 0
fi

# Host checks (required only for real builds)
[ "$(uname -m)" = "x86_64" ] || die "Official ImageBuilder requires an x86_64 Linux host (got: $(uname -m))"

for cmd in curl tar zstd make awk sed grep sort find sha256sum git; do
	command -v "$cmd" >/dev/null 2>&1 || die "Missing required host tool: ${cmd}"
done

actual_key_sha256="$(sha256sum "$FEED_KEY_SRC" | awk '{print $1}')"
if [ "$actual_key_sha256" != "$PINNED_FEED_KEY_SHA256" ]; then
	die "Feed signing key SHA-256 mismatch (expected ${PINNED_FEED_KEY_SHA256}, got ${actual_key_sha256})"
fi

if [ "$DO_CLEAN" -eq 1 ]; then
	log "Cleaning target build directory: ${IB_ROOT_DIR}"
	rm -rf "$IB_ROOT_DIR"
	rm -f "${OUTPUT_DIR}/${UPSTREAM}-${PLATFORM_LABEL}-"*
fi

ARCHIVE_DIR="${IB_CACHE_DIR:-$IB_ROOT_DIR}"
mkdir -p "$IB_ROOT_DIR" "$PROFILE_WORK_DIR" "$OUTPUT_DIR" "$ARCHIVE_DIR"

# Serialize access to shared IB_DIR across concurrent local multi-board builds
if command -v flock >/dev/null 2>&1; then
	exec 9>"${IB_ROOT_DIR}/.ib.lock"
	flock -x 9
fi

log "Using ${UPSTREAM} release: ${VERSION} (ROOTFS_PARTSIZE=${ROOTFS_PARTSIZE}M, rev=${OPIB_REVISION})"

IB_ARCHIVE="${ARCHIVE_DIR}/$(basename "$IB_URL")"
TEMP_PATHS=()
cleanup() {
	local rc=$?
	local p
	for p in "${TEMP_PATHS[@]}"; do
		if [ -e "$p" ]; then
			rm -rf "$p" || true
		fi
	done
	return "$rc"
}
trap cleanup EXIT

download_with_retry() {
	local url="$1"
	local dest="$2"
	local part="${dest}.part.$$"
	TEMP_PATHS+=("$part")
	curl -fL --http1.1 --connect-timeout 15 --max-time 600 \
		--retry 5 --retry-all-errors --retry-delay 3 \
		-o "$part" "$url" || die "Failed to download ${url}"
	mv -f "$part" "$dest"
}

verify_archive_sha256() {
	local archive="$1"
	local expected="$2"
	local actual
	actual="$(sha256sum "$archive" | awk '{print $1}')"
	[ "$actual" = "$expected" ]
}

expected_ib_sha256=""
remote_etag=""

if [ "$UPSTREAM" = "istoreos" ]; then
	headers="$(curl -fsSI --connect-timeout 10 --max-time 20 "$IB_URL" 2>/dev/null || true)"
	remote_etag="$(awk '
		BEGIN { IGNORECASE = 1 }
		/^etag:/ { sub(/^[^:]+:[[:space:]]*/, ""); gsub(/[\r"]/, ""); print; exit }
	' <<< "$headers")"
	if [ -z "$remote_etag" ]; then
		remote_etag="$(awk '
			BEGIN { IGNORECASE = 1 }
			/^last-modified:/ { sub(/^[^:]+:[[:space:]]*/, ""); gsub(/\r/, ""); print; exit }
		' <<< "$headers")"
	fi
	if [ -n "$remote_etag" ] && [ -f "${IB_DIR}/.etag" ]; then
		local_etag="$(cat "${IB_DIR}/.etag" 2>/dev/null || true)"
		if [ "$local_etag" != "$remote_etag" ]; then
			log "iStoreOS snapshot updated (${local_etag} -> ${remote_etag}); refreshing ImageBuilder"
			rm -rf "$IB_DIR" "$IB_ARCHIVE" "${IB_ARCHIVE}.etag"
		fi
	fi
	if [ -n "$remote_etag" ] && [ -f "$IB_ARCHIVE" ] && [ -f "${IB_ARCHIVE}.etag" ]; then
		cached_etag="$(cat "${IB_ARCHIVE}.etag" 2>/dev/null || true)"
		if [ "$cached_etag" != "$remote_etag" ]; then
			rm -f "$IB_ARCHIVE" "${IB_ARCHIVE}.etag"
		fi
	fi
else
	sums_url="${UPSTREAM_URL}/releases/${VERSION}/targets/${TARGET}/${SUBTARGET}/sha256sums"
	sums_body="$(curl -fsSL --connect-timeout 10 --max-time 30 --retry 3 "$sums_url" 2>/dev/null || true)"
	[ -n "$sums_body" ] || die "Failed to fetch ImageBuilder sha256sums: ${sums_url}"
	expected_ib_sha256="$(awk -v fname="$(basename "$IB_URL")" '
		$2 == fname || $2 == "*" fname { print $1; exit }
	' <<< "$sums_body")"
	[[ "$expected_ib_sha256" =~ ^[0-9a-fA-F]{64}$ ]] || die "ImageBuilder entry missing from sha256sums for $(basename "$IB_URL")"
fi

if [ ! -f "${IB_DIR}/.extracted" ]; then
	if [ -f "$IB_ARCHIVE" ] && [ -n "$expected_ib_sha256" ]; then
		if ! verify_archive_sha256 "$IB_ARCHIVE" "$expected_ib_sha256"; then
			log "WARNING: Cached ImageBuilder failed SHA-256 check; re-downloading"
			rm -f "$IB_ARCHIVE"
		fi
	fi

	if [ ! -f "$IB_ARCHIVE" ]; then
		log "Downloading ImageBuilder: ${IB_URL}"
		download_with_retry "$IB_URL" "$IB_ARCHIVE"
		if [ -n "$remote_etag" ]; then
			printf '%s\n' "$remote_etag" > "${IB_ARCHIVE}.etag"
		fi
	else
		log "Reusing cached ImageBuilder archive: ${IB_ARCHIVE}"
	fi

	if [ -n "$expected_ib_sha256" ]; then
		verify_archive_sha256 "$IB_ARCHIVE" "$expected_ib_sha256" || \
			die "ImageBuilder SHA-256 verification failed for ${IB_ARCHIVE}"
		log "Verified ImageBuilder SHA-256: ${expected_ib_sha256}"
	fi

	rm -rf "$IB_DIR"
	extract_tmp="${IB_ROOT_DIR}/.extract.$$"
	TEMP_PATHS+=("$extract_tmp")
	mkdir -p "$extract_tmp"
	tar --zstd -xf "$IB_ARCHIVE" -C "$extract_tmp" || die "Failed to extract ImageBuilder archive"
	[ -d "${extract_tmp}/${IB_NAME}" ] || die "Expected directory ${IB_NAME} not found after extraction"
	mv "${extract_tmp}/${IB_NAME}" "$IB_DIR"
	rmdir "$extract_tmp" 2>/dev/null || true
	if [ -n "$remote_etag" ]; then
		printf '%s\n' "$remote_etag" > "${IB_DIR}/.etag"
	fi
	touch "${IB_DIR}/.extracted"

	if [ -z "${IB_CACHE_DIR:-}" ]; then
		rm -f "$IB_ARCHIVE" "${IB_ARCHIVE}.etag"
	fi
fi

# Enforce APK-only boundary (OpenWrt 25.x+; iStoreOS omits an empty repositories file until build time)
if [ -f "${IB_DIR}/repositories.conf" ] || ! grep -q '^CONFIG_USE_APK=y' "${IB_DIR}/.config"; then
	die "Unsupported non-APK ImageBuilder in ${IB_DIR}; op-ib requires OpenWrt 25.x+ (APK)"
fi
[ -f "${IB_DIR}/repositories" ] || : > "${IB_DIR}/repositories"

# Restore pristine repositories & .config on every run for idempotency
[ -f "${IB_DIR}/repositories.orig" ] || cp -f "${IB_DIR}/repositories" "${IB_DIR}/repositories.orig"
[ -f "${IB_DIR}/.config.orig" ] || cp -f "${IB_DIR}/.config" "${IB_DIR}/.config.orig"
cp -f "${IB_DIR}/repositories.orig" "${IB_DIR}/repositories"
cp -f "${IB_DIR}/.config.orig" "${IB_DIR}/.config"

mkdir -p "${IB_DIR}/keys"
cp -f "$FEED_KEY_SRC" "${IB_DIR}/keys/custom-feed.rsa.pub"

# Append OpenWrt release feeds on iStoreOS (iStoreOS ships a reduced package set)
if [ "$UPSTREAM" = "istoreos" ]; then
	owrt_version="$(sed -nE 's/^VERSION_NUMBER:=.*,([0-9]+\.[0-9]+\.[0-9]+)\)$/\1/p' "${IB_DIR}/include/version.mk" | tail -n 1 || true)"
	if [ -z "$owrt_version" ]; then
		owrt_version="$("${SCRIPT_DIR}/resolve-version.sh" openwrt latest x86)"
	fi
	owrt_mirror="${OPENWRT_MIRROR:-https://downloads.openwrt.org}"
	owrt_mirror="${owrt_mirror%/}"
	target_feed="${owrt_mirror}/releases/${owrt_version}/targets/${TARGET}/${SUBTARGET}/packages/packages.adb"
	grep -qxF "$target_feed" "${IB_DIR}/repositories" || printf '%s\n' "$target_feed" >> "${IB_DIR}/repositories"
	for feed in base luci packages routing telephony; do
		feed_entry="${owrt_mirror}/releases/${owrt_version}/packages/${ARCH}/${feed}/packages.adb"
		grep -qxF "$feed_entry" "${IB_DIR}/repositories" || printf '%s\n' "$feed_entry" >> "${IB_DIR}/repositories"
	done
fi

# Append third-party feed AFTER official upstream feeds
FEED_URL="https://qiusimons.github.io/OpenWrt-Add/${ARCH}/packages.adb"
grep -qxF "$FEED_URL" "${IB_DIR}/repositories" || printf '%s\n' "$FEED_URL" >> "${IB_DIR}/repositories"

# Disable unused image formats uniformly across all upstreams (build squashfs only)
for opt in \
	CONFIG_ISO_IMAGES \
	CONFIG_QCOW2_IMAGES \
	CONFIG_VDI_IMAGES \
	CONFIG_VMDK_IMAGES \
	CONFIG_VHDX_IMAGES \
	CONFIG_TARGET_ROOTFS_TARGZ \
	CONFIG_TARGET_ROOTFS_CPIOGZ \
	CONFIG_TARGET_ROOTFS_EXT4FS; do
	disable_config_opt "${IB_DIR}/.config" "$opt"
done
if [ "$TARGET" = "x86" ]; then
	disable_config_opt "${IB_DIR}/.config" CONFIG_GRUB_IMAGES
fi

OVERLAY_DIR="${PROFILE_WORK_DIR}/overlay"
PROFILE_BIN_DIR="${PROFILE_WORK_DIR}/bin"
BUILD_LOG="${PROFILE_WORK_DIR}/build.log"
rm -rf "$OVERLAY_DIR" "$PROFILE_BIN_DIR"
mkdir -p "$OVERLAY_DIR" "$PROFILE_BIN_DIR"

if [ -d "${ROOT_DIR}/files" ]; then
	cp -af "${ROOT_DIR}/files/." "$OVERLAY_DIR/"
fi

mkdir -p "${OVERLAY_DIR}/etc/apk/repositories.d"
printf '%s\n' "$FEED_URL" > "${OVERLAY_DIR}/etc/apk/repositories.d/customfeeds.list"

SKIPPED_PACKAGES=()

write_opib_release() {
	mkdir -p "${OVERLAY_DIR}/etc"
	cat > "${OVERLAY_DIR}/etc/opib-release" <<EOF
OPIB_UPSTREAM="${UPSTREAM}"
OPIB_VERSION="${VERSION}"
OPIB_TARGET="${TARGET}/${SUBTARGET}"
OPIB_PROFILE="${PROFILE}"
OPIB_REVISION="${OPIB_REVISION}"
OPIB_BUILD_DATE="${BUILD_DATE}"
OPIB_SKIPPED_PACKAGES="${SKIPPED_PACKAGES[*]:-}"
EOF
}

IB_EXTRA_ARGS=()
if grep -q 'ROOTFS_FILESYSTEM' "${IB_DIR}/Makefile"; then
	IB_EXTRA_ARGS+=("ROOTFS_FILESYSTEM=squashfs")
fi

build_firmware() {
	local packages="$1"
	write_opib_release
	rm -rf "$PROFILE_BIN_DIR"
	mkdir -p "$PROFILE_BIN_DIR"
	make -C "$IB_DIR" image \
		PROFILE="$PROFILE" \
		PACKAGES="$packages" \
		FILES="$OVERLAY_DIR" \
		BIN_DIR="$PROFILE_BIN_DIR" \
		ROOTFS_PARTSIZE="$ROOTFS_PARTSIZE" \
		"${IB_EXTRA_ARGS[@]}" 2>&1 | tee "$BUILD_LOG"
}

is_required_package() {
	local needle="$1"
	local req
	for req in "${REQUIRED_PACKAGES[@]}"; do
		[ "$req" = "$needle" ] && return 0
	done
	return 1
}

array_contains() {
	local needle="$1"
	shift
	local elem
	for elem in "$@"; do
		[ "$elem" = "$needle" ] && return 0
	done
	return 1
}

log "Assembling firmware for ${PROFILE} (${UPSTREAM} ${VERSION}, rev ${OPIB_REVISION})..."
skip_round=0
download_retry=0

while :; do
	current_packages="${PKG_LIST[*]}"
	if build_firmware "$current_packages"; then
		break
	fi

	# 1. Check transient download/index failures BEFORE skipping any packages
	if download_failure_in_log "$BUILD_LOG"; then
		if [ "$download_retry" -lt "$MAX_DOWNLOAD_RETRIES" ]; then
			download_retry=$((download_retry + 1))
			log "WARNING: transient download/index failure, retrying build (${download_retry}/${MAX_DOWNLOAD_RETRIES})"
			sleep "$((download_retry * 15))"
			continue
		fi
		die "Persistent download/index failure after ${MAX_DOWNLOAD_RETRIES} retries. See ${BUILD_LOG}"
	fi

	# 2. Parse missing & ABI-conflicting packages (including world[...] parent chains)
	missing_pkgs=()
	conflict_pkgs=()
	while IFS=' ' read -r kind pkg; do
		[ -n "$pkg" ] || continue
		if [ "$kind" = "missing" ]; then
			array_contains "$pkg" "${missing_pkgs[@]}" || missing_pkgs+=("$pkg")
		elif [ "$kind" = "conflict" ]; then
			array_contains "$pkg" "${conflict_pkgs[@]}" || conflict_pkgs+=("$pkg")
		fi
	done < <(parse_apk_solver_failures "$BUILD_LOG")

	# Auto-pair luci-i18n-<app>-zh-cn when luci-app-<app> is unavailable/conflicting
	paired_i18n=()
	for pkg in "${missing_pkgs[@]}" "${conflict_pkgs[@]}"; do
		if [[ "$pkg" == luci-app-* ]]; then
			i18n_pkg="luci-i18n-${pkg#luci-app-}-zh-cn"
			array_contains "$i18n_pkg" "${PKG_LIST[@]}" && paired_i18n+=("$i18n_pkg")
		fi
	done
	for i18n_pkg in "${paired_i18n[@]}"; do
		array_contains "$i18n_pkg" "${missing_pkgs[@]}" || missing_pkgs+=("$i18n_pkg")
	done

	kept=()
	round_missing=()
	round_conflict=()

	for pkg in "${PKG_LIST[@]}"; do
		if array_contains "$pkg" "${missing_pkgs[@]}"; then
			array_contains "$pkg" "${round_missing[@]}" || round_missing+=("$pkg")
		elif array_contains "$pkg" "${conflict_pkgs[@]}"; then
			array_contains "$pkg" "${round_conflict[@]}" || round_conflict+=("$pkg")
		else
			kept+=("$pkg")
		fi
	done

	for pkg in "${conflict_pkgs[@]}"; do
		if ! array_contains "-${pkg}" "${kept[@]}"; then
			kept+=("-${pkg}")
			array_contains "$pkg" "${round_conflict[@]}" || round_conflict+=("$pkg")
		fi
	done

	round_skipped=("${round_missing[@]}" "${round_conflict[@]}")
	next_packages="${kept[*]}"

	if [ "${#round_skipped[@]}" -eq 0 ] || [ "$next_packages" = "$current_packages" ]; then
		die "Firmware build failed without recoverable package changes. See ${BUILD_LOG}"
	fi

	# 3. Circuit breakers: protect critical packages and guard against whole-feed collapse
	for pkg in "${round_skipped[@]}"; do
		if is_required_package "$pkg"; then
			die "Critical required package unavailable/conflicting: ${pkg}. See ${BUILD_LOG}"
		fi
	done

	if [ "${#round_skipped[@]}" -gt "$MAX_SINGLE_ROUND_SKIPS" ]; then
		die "Too many packages failed in a single round (${#round_skipped[@]} > ${MAX_SINGLE_ROUND_SKIPS}): ${round_skipped[*]}. Possible feed outage; see ${BUILD_LOG}"
	fi

	skip_round=$((skip_round + 1))
	if [ "$skip_round" -gt "$MAX_SKIP_ROUNDS" ]; then
		die "Exceeded max skip rounds (${MAX_SKIP_ROUNDS}); last skipped: ${round_skipped[*]}. See ${BUILD_LOG}"
	fi

	[ "${#round_missing[@]}" -eq 0 ] || log "WARNING: Package(s) not available in repositories, skipping: ${round_missing[*]}"
	[ "${#round_conflict[@]}" -eq 0 ] || log "WARNING: Package(s) built for a different kernel ABI, skipping: ${round_conflict[*]}"

	for pkg in "${round_skipped[@]}"; do
		array_contains "$pkg" "${SKIPPED_PACKAGES[@]}" || SKIPPED_PACKAGES+=("$pkg")
	done
	PKG_LIST=("${kept[@]}")
done

if [ "${#SKIPPED_PACKAGES[@]}" -gt 0 ]; then
	log "WARNING: Firmware built without unavailable package(s): ${SKIPPED_PACKAGES[*]}"
	if [ -n "${GITHUB_ACTIONS:-}" ]; then
		printf '::warning title=Skipped Packages (%s)::%s\n' "$PROFILE" "${SKIPPED_PACKAGES[*]}"
	fi
fi

[ -d "$PROFILE_BIN_DIR" ] || die "Output directory not found: ${PROFILE_BIN_DIR}"

# Clean stale outputs for this upstream + platform before copying new images & checksums
rm -f "${OUTPUT_DIR}/${UPSTREAM}-${PLATFORM_LABEL}-"*

SAVED_ROWS=()
saved_count=0
while IFS= read -r img; do
	[ -n "$img" ] || continue
	fname="$(basename "$img")"
	# shellcheck disable=SC2016
	escaped_prefix="$(printf '%s' "${UPSTREAM}-" | sed 's/[.[\*^$()+?{|]/\\&/g')"
	# shellcheck disable=SC2016
	escaped_mid="$(printf '%s' "${TARGET}-${SUBTARGET}-${PROFILE}-" | sed 's/[.[\*^$()+?{|]/\\&/g')"
	clean_suffix="$(printf '%s\n' "$fname" | sed -E "s/^${escaped_prefix}(.*-)?${escaped_mid}//")"
	out_name="${UPSTREAM}-${PLATFORM_LABEL}-${VERSION}-${BUILD_DATE}-${clean_suffix}"
	cp -f "$img" "${OUTPUT_DIR}/${out_name}"
	(
		cd "$OUTPUT_DIR"
		sha256sum "$out_name" > "${out_name}.sha256"
	)
	img_size="$(du -h "${OUTPUT_DIR}/${out_name}" | awk '{print $1}')"
	img_sha="$(awk '{print $1}' "${OUTPUT_DIR}/${out_name}.sha256")"
	SAVED_ROWS+=("| \`${out_name}\` | ${img_size} | \`${img_sha}\` |")
	log "Saved: ${out_name} (${img_size}, sha256=${img_sha:0:12}...)"
	saved_count=$((saved_count + 1))
done < <(find "$PROFILE_BIN_DIR" -maxdepth 4 -type f -name "$MATCH_PATTERN" | sort)

[ "$saved_count" -gt 0 ] || die "No firmware image matched '${MATCH_PATTERN}' in ${PROFILE_BIN_DIR}"

kernel_ver="$(grep -m1 -oE 'kernel-[0-9]+\.[0-9]+\.[0-9]+' "$BUILD_LOG" 2>/dev/null | sed 's/^kernel-//' || true)"
[ -n "$kernel_ver" ] || kernel_ver="unknown"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
	# shellcheck disable=SC2016
	{
		printf '### Build Summary: %s (%s %s)\n\n' "$PLATFORM_LABEL" "$UPSTREAM" "$VERSION"
		printf -- '- **Target / Profile**: `%s/%s` / `%s`\n' "$TARGET" "$SUBTARGET" "$PROFILE"
		printf -- '- **Kernel**: `%s` | **Rootfs**: `%s MiB` | **Revision**: `%s`\n' "$kernel_ver" "$ROOTFS_PARTSIZE" "$OPIB_REVISION"
		if [ "${#SKIPPED_PACKAGES[@]}" -gt 0 ]; then
			printf -- '- **Skipped Packages**: `%s`\n' "${SKIPPED_PACKAGES[*]}"
		else
			printf -- '- **Skipped Packages**: none\n'
		fi
		printf '\n| Artifact | Size | SHA-256 |\n| :--- | :---: | :--- |\n'
		printf '%s\n' "${SAVED_ROWS[@]}"
		printf '\n'
	} >> "$GITHUB_STEP_SUMMARY"
fi

log "Build completed successfully for ${PROFILE} (${saved_count} image(s))."
