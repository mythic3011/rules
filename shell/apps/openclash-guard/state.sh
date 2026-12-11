#!/bin/sh
# Shared runtime lock and distribution receipt helpers for openclash-guard.
set -eu

_GUARD_LOCK_HELD=0

_guard_lock_path() { printf '%s\n' "${GUARD_LOCK_PATH:-/var/lock/openclash-guard.lock}"; }
_guard_lock_acquire() { lock_acquire "$(_guard_lock_path)" "${GUARD_LOCK_TIMEOUT:-30}" && _GUARD_LOCK_HELD=1; }
_guard_lock_release() { [ "$_GUARD_LOCK_HELD" = 1 ] || return 0; lock_release "$(_guard_lock_path)" || true; _GUARD_LOCK_HELD=0; }

_guard_distribution_state_path() {
    if [ -n "${GUARD_DISTRIBUTION_STATE_FILE:-}" ]; then printf '%s\n' "$GUARD_DISTRIBUTION_STATE_FILE"
    elif [ -n "${GUARD_POLICY_FILE:-}" ]; then printf '%s/distribution-state\n' "$(dirname "$GUARD_POLICY_FILE")"
    else printf '%s/etc/openclash-guard/distribution-state\n' "${GUARD_PREFIX:-}"; fi
}

_guard_distribution_selected() {
    _gds_f=$(_guard_distribution_state_path)
    [ -f "$_gds_f" ] || return 1
    while IFS= read -r _gds_l || [ -n "$_gds_l" ]; do
        case $_gds_l in selectedSource=*) printf '%s\n' "${_gds_l#selectedSource=}"; return 0 ;; esac
    done < "$_gds_f"
}

_guard_distribution_selected_or_none() {
    _gdson=$(_guard_distribution_selected 2>/dev/null) || _gdson=
    printf '%s\n' "${_gdson:-none}"
}

_guard_distribution_record() {
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && return 0
    _gdr_f=$(_guard_distribution_state_path)
    if [ "${4:-0}" = 1 ] && [ -f "$_gdr_f" ]; then
        _gdr_s=; _gdr_p=; _gdr_t=; _gdr_gs=0; _gdr_gp=0; _gdr_gt=0
        while IFS= read -r _gdr_l || [ -n "$_gdr_l" ]; do
            case $_gdr_l in
                selectedSource=*) [ "$_gdr_gs" = 0 ] && { _gdr_s=${_gdr_l#selectedSource=}; _gdr_gs=1; } ;;
                policyURL=*) [ "$_gdr_gp" = 0 ] && { _gdr_p=${_gdr_l#policyURL=}; _gdr_gp=1; } ;;
                templatesURL=*) [ "$_gdr_gt" = 0 ] && { _gdr_t=${_gdr_l#templatesURL=}; _gdr_gt=1; } ;;
            esac
        done < "$_gdr_f"
        [ "$_gdr_s" = "$1" ] && [ "$_gdr_p" = "${2:-}" ] && [ "$_gdr_t" = "${3:-}" ] && return 0
    fi
    mkdir -p "$(dirname "$_gdr_f")"
    _gdr_tmp=$(file_mktemp "$(dirname "$_gdr_f")") || return 1
    printf 'selectedSource=%s\npolicyURL=%s\ntemplatesURL=%s\nlastRefresh=%s\n' \
        "$1" "${2:-}" "${3:-}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$_gdr_tmp"
    file_atomic_replace "$_gdr_f" "$_gdr_tmp" || { rm -f "$_gdr_tmp"; return 1; }
    rm -f "$_gdr_tmp"
}
