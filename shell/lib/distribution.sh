#!/bin/sh
# Generated distribution catalog for cold-start runtime policy refresh.
# Prefix: guard_distribution_
set -eu

# BEGIN GENERATED DISTRIBUTION CATALOG
_GUARD_DISTRIBUTION_RAW_BASE='https://raw.githubusercontent.com/mythic3011/rules/refs/heads/main'
_GUARD_DISTRIBUTION_CDN_BASE='https://cdn.jsdelivr.net/gh/mythic3011/rules@main'
_GUARD_DISTRIBUTION_ARTIFACT='dist/openclash-guard.sh'
_GUARD_DISTRIBUTION_MANIFEST='dist/manifest.json'
_GUARD_DISTRIBUTION_CHECKSUM='dist/openclash-guard.sha256'
_GUARD_DISTRIBUTION_POLICY='cfg/runtime/openclash-guard.json'
_GUARD_DISTRIBUTION_TEMPLATES='cfg/runtime/openclash-guard-templates.json'
_GUARD_DISTRIBUTION_SIGNATURE='dist/openclash-guard.sh.sig'
_GUARD_DISTRIBUTION_PUBLIC_KEY='untrusted comment: rules release signing 2026-11-23
RWQY0Y5Xcgo1nqOGFWAAHLjWO0g/usQsB6rM688U3OwARuDL40183UBF'
# END GENERATED DISTRIBUTION CATALOG

_guard_distribution_base() {
    [ -n "${2:-}" ] && { printf '%s\n' "${2%/}"; return 0; }
    case ${1:-} in
        github-raw|raw) printf '%s\n' "$_GUARD_DISTRIBUTION_RAW_BASE" ;;
        jsdelivr|cdn) printf '%s\n' "$_GUARD_DISTRIBUTION_CDN_BASE" ;;
        *) return 1 ;;
    esac
}

_guard_distribution_url() {
    _gd_b=$(_guard_distribution_base "${1:-}" "${3:-}") || return $?
    printf '%s/%s\n' "$_gd_b" "${2#/}"
}

_guard_distribution_policy_url() { _guard_distribution_url "${1:-}" "$_GUARD_DISTRIBUTION_POLICY" "${2:-}"; }
_guard_distribution_templates_url() { _guard_distribution_url "${1:-}" "$_GUARD_DISTRIBUTION_TEMPLATES" "${2:-}"; }

guard_distribution_validate_bundle() {
    [ -s "${1:-}" ] || return 1
    _gd_shebang=$(printf '%s%s' '#!' '/bin/sh')
    awk -v s="$_gd_shebang" '
        NR == 1 { h1 = ($0 == s) }
        $0 == s { sc++ }
        /^main "\$@"$/ { mc++ }
        /^# GENERATED FILE/ { gf = 1 }
        END { exit !(h1 && sc == 1 && mc == 1 && gf) }
    ' "$1" && /bin/sh -n "$1"
}

guard_distribution_fetch_bundle() {
    _gd_dest=${1:-}; _gd_src=${2:-auto}
    [ -n "$_gd_dest" ] || return 2
    case $_gd_src in
        auto) _gd_sources="github-raw jsdelivr" ;;
        github-raw|raw|jsdelivr|cdn) _gd_sources=$_gd_src ;;
        *) return 2 ;;
    esac
    if ! command -v usign >/dev/null 2>&1; then
        if command -v cli_error >/dev/null 2>&1; then cli_error "usign is required for release verification"
        elif command -v log_error >/dev/null 2>&1; then log_error "usign is required for release verification"
        else printf '%s\n' "error: usign is required for release verification" >&2; fi
        return 1
    fi
    mkdir -p "$(dirname "$_gd_dest")"
    _gd_to=${GUARD_FETCH_TIMEOUT:-30}; _gd_max=${GUARD_MAX_BUNDLE_BYTES:-2097152}
    for _gd_item in $_gd_sources; do
        _gd_a=; _gd_c=; _gd_m=; _gd_s=; _gd_k=
        _gd_a=$(file_mktemp) && _gd_c=$(file_mktemp) && _gd_m=$(file_mktemp) && \
            _gd_s=$(file_mktemp) && _gd_k=$(file_mktemp) || { rm -f "${_gd_a:-}" "${_gd_c:-}" "${_gd_m:-}" "${_gd_s:-}" "${_gd_k:-}"; return 1; }
        printf '%s\n' "$_GUARD_DISTRIBUTION_PUBLIC_KEY" > "$_gd_k"
        _gd_au=$(_guard_distribution_url "$_gd_item" "$_GUARD_DISTRIBUTION_ARTIFACT") && \
            _gd_cu=$(_guard_distribution_url "$_gd_item" "$_GUARD_DISTRIBUTION_CHECKSUM") && \
            _gd_mu=$(_guard_distribution_url "$_gd_item" "$_GUARD_DISTRIBUTION_MANIFEST") || {
                rm -f "$_gd_a" "$_gd_c" "$_gd_m" "$_gd_s" "$_gd_k"; continue
            }
        _gd_su=$(_guard_distribution_url "$_gd_item" "$_GUARD_DISTRIBUTION_SIGNATURE") || {
            rm -f "$_gd_a" "$_gd_c" "$_gd_m" "$_gd_s" "$_gd_k"; return 1
        }
        if fetch_http "$_gd_au" "$_gd_a" "$_gd_to" 1 "$_gd_max" && \
            fetch_http "$_gd_cu" "$_gd_c" "$_gd_to" 1 4096 && \
            fetch_http "$_gd_mu" "$_gd_m" "$_gd_to" 1 65536 && \
            fetch_http "$_gd_su" "$_gd_s" "$_gd_to" 1 4096 && \
            usign -V -q -m "$_gd_a" -p "$_gd_k" -x "$_gd_s"; then
            _gd_exp=$(awk 'NF {print $1; exit}' "$_gd_c")
            _gd_act=$(file_sha256 "$_gd_a") || _gd_act=
            if command -v json_get >/dev/null 2>&1; then _gd_pair=$(json_get "$_gd_m" sha256 2>/dev/null) || _gd_pair=
            else _gd_pair=$(awk '/"sha256"[[:space:]]*:/ { sub(/.*"sha256"[[:space:]]*:[[:space:]]*"/, ""); sub(/".*/, ""); if ($0 ~ /^[0-9a-fA-F]+$/) { print; exit } }' "$_gd_m"); fi
            if [ -n "$_gd_act" ] && [ "$_gd_act" = "$_gd_exp" ] && [ "$_gd_act" = "$_gd_pair" ] && \
                chmod 0755 "$_gd_a" && guard_distribution_validate_bundle "$_gd_a" && \
                file_atomic_replace "$_gd_dest" "$_gd_a" 0755; then
                chmod 0755 "$_gd_dest" 2>/dev/null || true
                rm -f "$_gd_a" "$_gd_c" "$_gd_m" "$_gd_s" "$_gd_k"
                return 0
            fi
        fi
        rm -f "$_gd_a" "$_gd_c" "$_gd_m" "$_gd_s" "$_gd_k"
    done
    return 1
}
