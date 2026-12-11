#!/bin/sh
# Verified OpenClash Dev Package Installer
REPO_API_URL="https://api.github.com/repos/vernesong/OpenClash/contents/dev?ref=package"
RAW_FILE_PREFIX="https://testingcf.jsdelivr.net/gh/vernesong/OpenClash@refs/heads/package/dev"
WORK_DIR="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK_DIR"' EXIT INT TERM

die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

fetch_https() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --connect-timeout 15 --max-time "${3:-60}" --max-redirs 3 -o "$2" -- "$1"
    elif command -v wget >/dev/null 2>&1; then
        if wget --help 2>&1 | grep -q -- '--https-only'; then
            wget --https-only --secure-protocol=TLSv1_2 --max-redirect=3 --timeout=30 -qO "$2" -- "$1"
        else
            wget -qO "$2" -- "$1"
        fi
    else
        return 1
    fi
}

compute_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print tolower($1)}'
    elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print tolower($1)}'
    elif command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 "$1" | awk '{print tolower($NF)}'
    else return 1; fi
}

if command -v opkg >/dev/null 2>&1; then PKG_MGR=opkg EXT=ipk
elif command -v apk >/dev/null 2>&1; then PKG_MGR=apk EXT=apk
else die "No supported package manager (opkg/apk) found."; fi

[ -n "${OPENCLASH_PKG_SHA256:-}" ] || die "OPENCLASH_PKG_SHA256 (64-hex SHA-256) is required."
EXPECTED_SHA="$(printf '%s' "$OPENCLASH_PKG_SHA256" | tr 'A-F' 'a-f')"
printf '%s\n' "$EXPECTED_SHA" | LC_ALL=C grep -qE '^[0-9a-f]{64}$' || die "Invalid OPENCLASH_PKG_SHA256 format."

API_JSON="${WORK_DIR}/api.json"
fetch_https "$REPO_API_URL" "$API_JSON" 60 || die "Failed to fetch release metadata."
FILE_NAME="$(grep -oE '"name":\s*"[^\"]+\.'"$EXT"'"' "$API_JSON" | sed -E 's/.*"([^\"]+)".*/\1/' | head -n 1 || true)"
case "$FILE_NAME" in ''|*/*|*..*) die "No safe .$EXT package found." ;; esac
printf '%s' "$FILE_NAME" | LC_ALL=C grep -q '[[:space:][:cntrl:]]' && die "Invalid package filename."

TEMP_FILE="${WORK_DIR}/openclash.${EXT}"
fetch_https "$RAW_FILE_PREFIX/$FILE_NAME" "$TEMP_FILE" 300 && [ -s "$TEMP_FILE" ] || die "Download failed."
ACTUAL_SHA="$(compute_sha256 "$TEMP_FILE")" || die "sha256sum/shasum/openssl missing."
[ "$ACTUAL_SHA" = "$EXPECTED_SHA" ] || die "SHA-256 mismatch: expected=$EXPECTED_SHA actual=$ACTUAL_SHA"

if [ "$PKG_MGR" = opkg ]; then opkg install --force-reinstall "$TEMP_FILE"; else apk add -q --force-overwrite --clean-protected "$TEMP_FILE"; fi || die "Package install failed."
rm -f "$TEMP_FILE"

uci set openclash.config.release_branch=dev
uci set openclash.config.github_address_mod='https://testingcf.jsdelivr.net/'
uci commit openclash
/usr/share/openclash/openclash_core.sh || die "Core update failed."
uci set openclash.config.enable='1'
uci commit openclash
/etc/init.d/openclash restart >/dev/null 2>&1 || true
