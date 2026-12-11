#!/bin/sh
# Install or update a cron job that refreshes generated adblock outputs on OpenWrt.
set -eu

RULES_BRANCH="${RULES_BRANCH:-main}" RULES_REPO="${RULES_REPO:-mythic3011/rules}"
SCRIPT_URL="${SCRIPT_URL:-https://testingcf.jsdelivr.net/gh/${RULES_REPO}@refs/heads/${RULES_BRANCH}/setup/openclash/scripts/apply_adblock_dnsmasq.sh}"
MANIFEST_URL="${MANIFEST_URL:-https://testingcf.jsdelivr.net/gh/${RULES_REPO}@refs/heads/${RULES_BRANCH}/setup/openclash/scripts/manifests/adblock.json}"
CRON_SCHEDULE="${CRON_SCHEDULE:-17 */12 * * *}" INSTALL_PATH="${INSTALL_PATH:-/usr/bin/rules-apply-adblock}"
AUTO_INSTALL_DEPS="${AUTO_INSTALL_DEPS:-1}" ALLOW_LEGACY_FALLBACK="${ALLOW_LEGACY_FALLBACK:-1}"
ENABLE_HOSTS_MERGE="${ENABLE_HOSTS_MERGE:-0}" ENABLE_ADBLOCK="${ENABLE_ADBLOCK:-1}"
ENABLE_TRACKING_BLOCK="${ENABLE_TRACKING_BLOCK:-0}" ENABLE_TELEMETRY_BLOCK="${ENABLE_TELEMETRY_BLOCK:-0}"
ENABLE_MALWARE_BLOCK="${ENABLE_MALWARE_BLOCK:-0}" ENABLE_ADOBE_REMOTE="${ENABLE_ADOBE_REMOTE:-0}"
HOSTS_TARGET_FILE="${HOSTS_TARGET_FILE:-/etc/dnsmasq.custom-blocks.hosts}"
ADOBE_REMOTE_URL="${ADOBE_REMOTE_URL:-https://raw.githubusercontent.com/ethanaicode/Adobe-Block-Hosts-List/refs/heads/main/hosts}"
EXPECTED_SCRIPT_SHA256="${EXPECTED_SCRIPT_SHA256:-}" LOCAL_SCRIPT_PATH="${LOCAL_SCRIPT_PATH:-}"

log() { echo "[rules-adblock-cron] $*"; }
die() { log "$*" >&2; exit 1; }

validate_safe_value() {
    case "$2" in *\'*|*\"*|*\`*|*\$*|*\;*|*\|*|*\&*|*\>*|*\<*) die "invalid characters in $1" ;; esac
    printf '%s' "$2" | LC_ALL=C grep -q '[[:cntrl:][:space:]]' && die "invalid whitespace/control characters in $1" || :
}

validate_https_url() {
    validate_safe_value "$1" "$2"
    case "$2" in https://*@*|https://*..*) die "invalid URL in $1" ;; https://*[!/]) ;; *) die "$1 must be a valid https:// URL" ;; esac
}

validate_inputs() {
    case "$RULES_REPO" in *..*) die "invalid RULES_REPO" ;; esac
    printf '%s\n' "$RULES_REPO" | LC_ALL=C grep -qE '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' || die "invalid RULES_REPO"
    case "$RULES_BRANCH" in *..*) die "invalid RULES_BRANCH" ;; esac
    printf '%s\n' "$RULES_BRANCH" | LC_ALL=C grep -qE '^[A-Za-z0-9._/-]+$' || die "invalid RULES_BRANCH"
    validate_https_url SCRIPT_URL "$SCRIPT_URL"
    validate_https_url MANIFEST_URL "$MANIFEST_URL"
    validate_https_url ADOBE_REMOTE_URL "$ADOBE_REMOTE_URL"
    for p in "INSTALL_PATH:$INSTALL_PATH" "HOSTS_TARGET_FILE:$HOSTS_TARGET_FILE"; do
        validate_safe_value "${p%%:*}" "${p#*:}"
        case "${p#*:}" in /*) ;; *) die "${p%%:*} must be an absolute path" ;; esac
    done
    for b in "AUTO_INSTALL_DEPS:$AUTO_INSTALL_DEPS" "ALLOW_LEGACY_FALLBACK:$ALLOW_LEGACY_FALLBACK" \
             "ENABLE_HOSTS_MERGE:$ENABLE_HOSTS_MERGE" "ENABLE_ADBLOCK:$ENABLE_ADBLOCK" \
             "ENABLE_TRACKING_BLOCK:$ENABLE_TRACKING_BLOCK" "ENABLE_TELEMETRY_BLOCK:$ENABLE_TELEMETRY_BLOCK" \
             "ENABLE_MALWARE_BLOCK:$ENABLE_MALWARE_BLOCK" "ENABLE_ADOBE_REMOTE:$ENABLE_ADOBE_REMOTE"; do
        case "${b#*:}" in 0|1) ;; *) die "${b%%:*} must be 0 or 1" ;; esac
    done
    printf '%s' "$CRON_SCHEDULE" | LC_ALL=C grep -q '[[:cntrl:]]' && die "invalid control characters in CRON_SCHEDULE"
    printf '%s\n' "$CRON_SCHEDULE" | LC_ALL=C awk 'NF!=5{exit 1} {for(i=1;i<=5;i++) if($i!~/^[0-9*,\/-]+$/) exit 1}' || die "invalid CRON_SCHEDULE format"
}

compute_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print tolower($1)}'
    elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print tolower($1)}'
    elif command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 "$1" | awk '{print tolower($NF)}'
    else die "sha256sum, shasum, or openssl is required to verify script integrity"; fi
}

install_script() {
    work_dir="$(mktemp -d)" || die "failed to create temp dir"
    trap 'rm -rf "$work_dir"' EXIT INT TERM
    tmp_file="${work_dir}/script.sh"
    if [ -n "$LOCAL_SCRIPT_PATH" ]; then
        validate_safe_value LOCAL_SCRIPT_PATH "$LOCAL_SCRIPT_PATH"
        [ -f "$LOCAL_SCRIPT_PATH" ] || die "LOCAL_SCRIPT_PATH not found: $LOCAL_SCRIPT_PATH"
        cp "$LOCAL_SCRIPT_PATH" "$tmp_file"
    else
        [ -n "$EXPECTED_SCRIPT_SHA256" ] || die "EXPECTED_SCRIPT_SHA256 (or LOCAL_SCRIPT_PATH) is required for verified script install"
        expected_sha="$(printf '%s' "$EXPECTED_SCRIPT_SHA256" | tr 'A-F' 'a-f')"
        printf '%s\n' "$expected_sha" | LC_ALL=C grep -qE '^[0-9a-f]{64}$' || die "EXPECTED_SCRIPT_SHA256 must be a 64-character hex SHA-256 digest"
        curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --connect-timeout 15 --max-time 60 --max-redirs 0 --retry 5 --retry-delay 2 --url "$SCRIPT_URL" -o "$tmp_file"
        actual_sha="$(compute_sha256 "$tmp_file")"
        [ "$actual_sha" = "$expected_sha" ] || die "downloaded script SHA-256 mismatch (expected $expected_sha, got $actual_sha)"
    fi
    [ "$(awk 'NR==1{print substr($0,1,2)}' "$tmp_file")" = '#!' ] || die "installed script must start with #!"
    chmod 0755 "$tmp_file"
    mkdir -p "$(dirname "$INSTALL_PATH")"
    mv -f "$tmp_file" "$INSTALL_PATH"
    rm -rf "$work_dir"; trap - EXIT INT TERM
}

install_cron() {
    work_dir="$(mktemp -d)" || die "failed to create temp dir"
    trap 'rm -rf "$work_dir"' EXIT INT TERM
    tmp_cron="${work_dir}/crontab"
    crontab -l 2>/dev/null | grep -Fv -- "$INSTALL_PATH" > "$tmp_cron" || true
    printf "%s AUTO_INSTALL_DEPS='%s' ALLOW_LEGACY_FALLBACK='%s' MANIFEST_URL='%s' ENABLE_ADBLOCK='%s' ENABLE_TRACKING_BLOCK='%s' ENABLE_TELEMETRY_BLOCK='%s' ENABLE_MALWARE_BLOCK='%s' ENABLE_HOSTS_MERGE='%s' ENABLE_ADOBE_REMOTE='%s' HOSTS_TARGET_FILE='%s' ADOBE_REMOTE_URL='%s' RULES_BRANCH='%s' RULES_REPO='%s' '%s' >/tmp/rules-adblock-cron.log 2>&1\n" \
        "$CRON_SCHEDULE" "$AUTO_INSTALL_DEPS" "$ALLOW_LEGACY_FALLBACK" "$MANIFEST_URL" \
        "$ENABLE_ADBLOCK" "$ENABLE_TRACKING_BLOCK" "$ENABLE_TELEMETRY_BLOCK" "$ENABLE_MALWARE_BLOCK" \
        "$ENABLE_HOSTS_MERGE" "$ENABLE_ADOBE_REMOTE" "$HOSTS_TARGET_FILE" "$ADOBE_REMOTE_URL" \
        "$RULES_BRANCH" "$RULES_REPO" "$INSTALL_PATH" >> "$tmp_cron"
    crontab "$tmp_cron"
    rm -rf "$work_dir"; trap - EXIT INT TERM
}

main() {
    validate_inputs
    log "installing refresh script to $INSTALL_PATH"
    install_script
    log "running script once"
    AUTO_INSTALL_DEPS="$AUTO_INSTALL_DEPS" ALLOW_LEGACY_FALLBACK="$ALLOW_LEGACY_FALLBACK" MANIFEST_URL="$MANIFEST_URL" \
    ENABLE_ADBLOCK="$ENABLE_ADBLOCK" ENABLE_TRACKING_BLOCK="$ENABLE_TRACKING_BLOCK" ENABLE_TELEMETRY_BLOCK="$ENABLE_TELEMETRY_BLOCK" \
    ENABLE_MALWARE_BLOCK="$ENABLE_MALWARE_BLOCK" ENABLE_HOSTS_MERGE="$ENABLE_HOSTS_MERGE" ENABLE_ADOBE_REMOTE="$ENABLE_ADOBE_REMOTE" \
    HOSTS_TARGET_FILE="$HOSTS_TARGET_FILE" ADOBE_REMOTE_URL="$ADOBE_REMOTE_URL" RULES_BRANCH="$RULES_BRANCH" RULES_REPO="$RULES_REPO" "$INSTALL_PATH"
    log "installing cron schedule: $CRON_SCHEDULE"
    install_cron
    /etc/init.d/cron restart
    log "cron setup complete"
}

main "$@"
