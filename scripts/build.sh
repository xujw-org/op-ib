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
			# Capture mismatched kernel ABI if shown on any line inside the error section
			if (kernel_abi == "" && match($0, /\[kernel=[0-9]+(\.[0-9]+)+~/)) {
				abi = substr($0, RSTART + 8, RLENGTH - 9)
				kernel_abi = abi
				kernel_abi_re = abi
				gsub(/\./, "\\.", kernel_abi_re)
			}
			# Top-level entry: "  <pkg> (no such package):"
			if ($0 ~ /^[[:space:]]+[^[:space:]]+ \(no such package\):[[:space:]]*$/) {
				pkg = $1
				block_kind = "missing"
				in_breaks = 0
				emit("missing", pkg)
				next
			}
			# Top-level entry: "  <pkg>-<ver>:"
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
			# Trace top-level world[...] root packages for both missing & conflict chains
			if (index($0, "world[") > 0) {
				extract_world($0, (block_kind != "" ? block_kind : "conflict"))
			}
			# Record tokens inside breaks: blocks for END-pass ABI matching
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

if [ "${OPIB_BUILD_SOURCE_ONLY:-0}" = "1" ]; then
	return 0 2>/dev/null || exit 0
fi

TARGET="${1:-}"
SUBTARGET="${2:-}"
PROFILE="${3:-}"
PACKAGES_PROFILE="${4:-}"
VERSION="${5:-}"
UPSTREAM="${6:-openwrt}"

if [ -z "$TARGET" ] || [ -z "$SUBTARGET" ] || [ -z "$PROFILE" ] || [ -z "$PACKAGES_PROFILE" ]; then
	echo "Usage: $0 <TARGET> <SUBTARGET> <PROFILE> <PACKAGES_PROFILE> [VERSION] [UPSTREAM]" >&2
	exit 1
fi

# Up-front host and argument validation (fail fast before any network access)
[ "$(uname -m)" = "x86_64" ] || die "Official ImageBuilder requires an x86_64 Linux host (got: $(uname -m))"

for cmd in curl tar zstd make awk sed grep sort find sha256sum git; do
	command -v "$cmd" >/dev/null 2>&1 || die "Missing required host tool: ${cmd}"
done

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

case "${TARGET}/${SUBTARGET}" in
	x86/64)
		ARCH="x86_64"
		DEFAULT_PARTSIZE="1024"
		;;
	rockchip/armv8)
		ARCH="aarch64_generic"
		DEFAULT_PARTSIZE="512"
		;;
	*)
		die "Unsupported target/subtarget: ${TARGET}/${SUBTARGET}"
		;;
esac

if [ "$UPSTREAM" = "istoreos" ] && [ "${TARGET}/${SUBTARGET}" != "x86/64" ]; then
	die "iStoreOS ImageBuilder is x86/64 only (got: ${TARGET}/${SUBTARGET})"
fi

COMMON_PKG_FILE="${ROOT_DIR}/profiles/packages.common"
TARGET_PKG_FILE="${ROOT_DIR}/profiles/${PACKAGES_PROFILE}"
FEED_KEY_SRC="${ROOT_DIR}/files/etc/apk/keys/custom-feed.rsa.pub"

[ -f "$COMMON_PKG_FILE" ] || die "Package profile not found: ${COMMON_PKG_FILE}"
[ -f "$TARGET_PKG_FILE" ] || die "Package profile not found: ${TARGET_PKG_FILE}"
[ -f "$FEED_KEY_SRC" ] || die "Pinned feed signing key not found: ${FEED_KEY_SRC}"

actual_key_sha256="$(sha256sum "$FEED_KEY_SRC" | awk '{print $1}')"
if [ "$actual_key_sha256" != "$PINNED_FEED_KEY_SHA256" ]; then
	die "Feed signing key SHA-256 mismatch (expected ${PINNED_FEED_KEY_SHA256}, got ${actual_key_sha256})"
fi

ROOTFS_PARTSIZE="${ROOTFS_PARTSIZE:-$DEFAULT_PARTSIZE}"
[[ "$ROOTFS_PARTSIZE" =~ ^[0-9]+$ ]] || die "Invalid ROOTFS_PARTSIZE: ${ROOTFS_PARTSIZE}"

VERSION="$("${SCRIPT_DIR}/resolve-version.sh" "$UPSTREAM" "$VERSION" "$TARGET")"
log "Using ${UPSTREAM} release: ${VERSION} (ROOTFS_PARTSIZE=${ROOTFS_PARTSIZE}M)"

WORK_DIR="${ROOT_DIR}/build_${UPSTREAM}_${TARGET}_${SUBTARGET}_${PROFILE}"
OUTPUT_DIR="${ROOT_DIR}/artifact"
ARCHIVE_DIR="${IB_CACHE_DIR:-$WORK_DIR}"
mkdir -p "$WORK_DIR" "$OUTPUT_DIR" "$ARCHIVE_DIR"

if [ "$UPSTREAM" = "istoreos" ]; then
	IB_NAME="istoreos-imagebuilder-x86-64.Linux-x86_64"
	IB_URL="${UPSTREAM_URL}/iStoreOS/ib/x86_64/${IB_NAME}.tar.zst"
else
	IB_NAME="${UPSTREAM}-imagebuilder-${VERSION}-${TARGET}-${SUBTARGET}.Linux-x86_64"
	IB_URL="${UPSTREAM_URL}/releases/${VERSION}/targets/${TARGET}/${SUBTARGET}/${IB_NAME}.tar.zst"
fi
IB_DIR="${WORK_DIR}/${IB_NAME}"
IB_ARCHIVE="${ARCHIVE_DIR}/$(basename "$IB_URL")"

TEMP_PATHS=()
cleanup() {
	local p
	for p in "${TEMP_PATHS[@]}"; do
		[ -e "$p" ] && rm -rf "$p"
	done
}
trap cleanup EXIT INT TERM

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
	remote_etag="$(printf '%s\n' "$headers" | awk '
		BEGIN { IGNORECASE = 1 }
		/^etag:/ { sub(/^[^:]+:[[:space:]]*/, ""); gsub(/[\r"]/, ""); print; exit }
	')"
	if [ -z "$remote_etag" ]; then
		remote_etag="$(printf '%s\n' "$headers" | awk '
			BEGIN { IGNORECASE = 1 }
			/^last-modified:/ { sub(/^[^:]+:[[:space:]]*/, ""); gsub(/\r/, ""); print; exit }
		')"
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
	expected_ib_sha256="$(printf '%s\n' "$sums_body" | awk -v fname="$(basename "$IB_URL")" '
		$2 == fname || $2 == "*" fname { print $1; exit }
	')"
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
	extract_tmp="${WORK_DIR}/.extract.$$"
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

	# Keep cached archives only when IB_CACHE_DIR is explicitly requested
	if [ -z "${IB_CACHE_DIR:-}" ]; then
		rm -f "$IB_ARCHIVE" "${IB_ARCHIVE}.etag"
	fi
fi

# Enforce APK-only boundary (OpenWrt 25.x+)
if ! grep -q '^CONFIG_USE_APK=y' "${IB_DIR}/.config" || [ ! -f "${IB_DIR}/repositories" ]; then
	die "Unsupported non-APK ImageBuilder in ${IB_DIR}; op-ib requires OpenWrt 25.x+ (APK)"
fi

# Backup pristine ImageBuilder files once for idempotent local rebuilds
[ -f "${IB_DIR}/repositories.orig" ] || cp -f "${IB_DIR}/repositories" "${IB_DIR}/repositories.orig"
[ -f "${IB_DIR}/.config.orig" ] || cp -f "${IB_DIR}/.config" "${IB_DIR}/.config.orig"
cp -f "${IB_DIR}/repositories.orig" "${IB_DIR}/repositories"
cp -f "${IB_DIR}/.config.orig" "${IB_DIR}/.config"

mkdir -p "${IB_DIR}/keys"
cp -f "$FEED_KEY_SRC" "${IB_DIR}/keys/custom-feed.rsa.pub"

# Append userspace OpenWrt feeds on iStoreOS (excluding target kmod feed to avoid kernel ABI clashes)
if [ "$UPSTREAM" = "istoreos" ]; then
	owrt_version="$(sed -nE 's/^VERSION_NUMBER:=.*,([0-9]+\.[0-9]+\.[0-9]+)\)$/\1/p' "${IB_DIR}/include/version.mk" | tail -n 1 || true)"
	if [ -z "$owrt_version" ]; then
		owrt_version="$("${SCRIPT_DIR}/resolve-version.sh" openwrt latest x86)"
	fi
	owrt_mirror="${OPENWRT_MIRROR:-https://downloads.openwrt.org}"
	owrt_mirror="${owrt_mirror%/}"
	for feed in base luci packages routing telephony; do
		feed_entry="${owrt_mirror}/releases/${owrt_version}/packages/${ARCH}/${feed}/packages.adb"
		grep -qxF "$feed_entry" "${IB_DIR}/repositories" || printf '%s\n' "$feed_entry" >> "${IB_DIR}/repositories"
	done
fi

# Append third-party feed AFTER official upstream feeds so official packages win on equal versions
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

OVERLAY_DIR="${WORK_DIR}/overlay"
rm -rf "$OVERLAY_DIR"
mkdir -p "$OVERLAY_DIR"

if [ -d "${ROOT_DIR}/files" ]; then
	cp -af "${ROOT_DIR}/files/." "$OVERLAY_DIR/"
fi

mkdir -p "${OVERLAY_DIR}/etc/apk/repositories.d"
printf '%s\n' "$FEED_URL" > "${OVERLAY_DIR}/etc/apk/repositories.d/customfeeds.list"

read -r -a PKG_LIST <<< "$(load_packages "$COMMON_PKG_FILE") $(load_packages "$TARGET_PKG_FILE")"

# D5 (Option A): use mainline Linux 6.12 kmod-r8169 on x86 and exclude out-of-tree r8125/r8168
if [ "$TARGET" = "x86" ]; then
	PKG_LIST+=("-kmod-r8125" "-kmod-r8168")
fi

# Upstream-specific exclusions:
# - ImmortalWrt ships default-settings / rtl8152-vendor conflicts, built-in kernel BTF (-vmlinux-btf),
#   and native nft_fullcone (D4 Option A: exclude flowcone to avoid dual UDP Full-Cone).
if [ "$UPSTREAM" = "immortalwrt" ]; then
	PKG_LIST+=(
		"-default-settings"
		"-default-settings-chn"
		"-kmod-usb-net-rtl8152-vendor"
		"-luci-app-flowcone"
		"-luci-i18n-flowcone-zh-cn"
		"-flowcone"
		"-vmlinux-btf"
	)
fi

BUILD_LOG="${WORK_DIR}/build.log"
BUILD_DATE="${BUILD_DATE:-$(date -u +%Y-%m-%d)}"
OPIB_REVISION="$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null || echo 'unknown')"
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
OPIB_SKIPPED_PACKAGES="${SKIPPED_PACKAGES[*]}"
EOF
}

IB_EXTRA_ARGS=()
if grep -q 'ROOTFS_FILESYSTEM' "${IB_DIR}/Makefile"; then
	IB_EXTRA_ARGS+=("ROOTFS_FILESYSTEM=squashfs")
fi

IB_BIN_DIR="${IB_DIR}/bin/targets/${TARGET}/${SUBTARGET}"

build_firmware() {
	local packages="$1"
	write_opib_release
	if [ -d "$IB_BIN_DIR" ]; then
		rm -f "${IB_BIN_DIR}"/*"-${PROFILE}-"*
	fi
	make -C "$IB_DIR" image \
		PROFILE="$PROFILE" \
		PACKAGES="$packages" \
		FILES="$OVERLAY_DIR" \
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

	# 1. Check transient download / index fetch failures BEFORE stripping any packages
	if download_failure_in_log "$BUILD_LOG"; then
		if [ "$download_retry" -lt "$MAX_DOWNLOAD_RETRIES" ]; then
			download_retry=$((download_retry + 1))
			log "WARNING: transient download/index failure, retrying build (${download_retry}/${MAX_DOWNLOAD_RETRIES})"
			sleep $((download_retry * 15))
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

	# Exclude conflicting target-default packages (e.g. kmods pulled by DEVICE_PACKAGES)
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
fi

[ -d "$IB_BIN_DIR" ] || die "Output directory not found: ${IB_BIN_DIR}"

PLATFORM_LABEL="$(printf '%s\n' "$PROFILE" | sed 's/^friendlyarm_nanopi-/nanopi-/; s/^generic$/x86-64/')"

if [ "$TARGET" = "x86" ]; then
	MATCH_PATTERN="*-${PROFILE}-*combined-efi.img.gz"
else
	MATCH_PATTERN="*-${PROFILE}-*sysupgrade.img.gz"
fi

# Clean stale outputs for this upstream + platform before copying new images
rm -f "${OUTPUT_DIR}/${UPSTREAM}-${PLATFORM_LABEL}-"*

saved_count=0
while IFS= read -r img; do
	[ -n "$img" ] || continue
	fname="$(basename "$img")"
	escaped_prefix="$(printf '%s' "${UPSTREAM}-" | sed 's/[.[\*^$()+?{|]/\\&/g')"
	escaped_mid="$(printf '%s' "${TARGET}-${SUBTARGET}-${PROFILE}-" | sed 's/[.[\*^$()+?{|]/\\&/g')"
	clean_suffix="$(printf '%s\n' "$fname" | sed -E "s/^${escaped_prefix}(.*-)?${escaped_mid}//")"
	out_name="${UPSTREAM}-${PLATFORM_LABEL}-${VERSION}-${BUILD_DATE}-${clean_suffix}"
	cp -f "$img" "${OUTPUT_DIR}/${out_name}"
	log "Saved: ${out_name}"
	saved_count=$((saved_count + 1))
done < <(find "$IB_BIN_DIR" -maxdepth 1 -type f -name "$MATCH_PATTERN" | sort)

[ "$saved_count" -gt 0 ] || die "No firmware image matched '${MATCH_PATTERN}' in ${IB_BIN_DIR}"

log "Build completed successfully for ${PROFILE} (${saved_count} image(s))."
