#!/bin/sh
# Complete read-only bootstrap discovery for OpenClash Guard.
# Prefix: guard_preflight_
set -eu

_GUARD_PREFLIGHT_COMPLETE=0; _GUARD_PREFLIGHT_POLICY_FILE=; _GUARD_PREFLIGHT_TEMPLATES_FILE=
_GUARD_PREFLIGHT_SOURCE=; _GUARD_PREFLIGHT_POLICY_URL=; _GUARD_PREFLIGHT_TEMPLATES_URL=
_GUARD_PREFLIGHT_SOURCE_REASON=; _GUARD_PREFLIGHT_DIRECT_REASON=; _GUARD_PREFLIGHT_PROXY_REASON=
_GUARD_PREFLIGHT_TEMPLATE_IDS=; _GUARD_PREFLIGHT_TEMPLATE_REASON=; _GUARD_PREFLIGHT_SETUP_VALID=0
_GUARD_PREFLIGHT_SETUP_REASON=; _GUARD_PREFLIGHT_GUARD_INSTALLED=0; _GUARD_PREFLIGHT_CACHE_DIR=
_GUARD_PREFLIGHT_CACHE_TEMP=0; _GUARD_PREFLIGHT_POLICY_TEMP=0; _GUARD_PREFLIGHT_TEMPLATES_TEMP=0

guard_runtime_source() { printf '%s\n' "${_GUARD_PREFLIGHT_SOURCE:-none}"; }

guard_preflight_cleanup() {
    [ "${_GUARD_PREFLIGHT_POLICY_TEMP:-0}" = 1 ] && [ -f "${_GUARD_PREFLIGHT_POLICY_FILE:-}" ] && rm -f "$_GUARD_PREFLIGHT_POLICY_FILE"
    [ "${_GUARD_PREFLIGHT_TEMPLATES_TEMP:-0}" = 1 ] && [ -f "${_GUARD_PREFLIGHT_TEMPLATES_FILE:-}" ] && rm -f "$_GUARD_PREFLIGHT_TEMPLATES_FILE"
    if [ "${_GUARD_PREFLIGHT_CACHE_TEMP:-0}" = 1 ] && [ -d "${_GUARD_PREFLIGHT_CACHE_DIR:-}" ]; then
        rm -f "$_GUARD_PREFLIGHT_CACHE_DIR/direct.json" "$_GUARD_PREFLIGHT_CACHE_DIR"/route-*.json 2>/dev/null || true
        rmdir "$_GUARD_PREFLIGHT_CACHE_DIR" 2>/dev/null || true
    fi
    _GUARD_PREFLIGHT_POLICY_FILE=; _GUARD_PREFLIGHT_TEMPLATES_FILE=; _GUARD_PREFLIGHT_CACHE_DIR=
    _GUARD_PREFLIGHT_CACHE_TEMP=0; _GUARD_PREFLIGHT_POLICY_TEMP=0; _GUARD_PREFLIGHT_TEMPLATES_TEMP=0
}

guard_preflight_stage_distribution() {
    case ${1:-auto} in
        auto) _gps_list="github-raw jsdelivr" ;;
        github-raw|raw|jsdelivr|cdn) _gps_list=$1 ;;
        *) _GUARD_PREFLIGHT_SOURCE_REASON="unsupported distribution source: ${1:-}"; return 2 ;;
    esac
    _gps_base=${2:-}
    [ "${_GUARD_PREFLIGHT_POLICY_TEMP:-0}" = 1 ] && [ -f "${_GUARD_PREFLIGHT_POLICY_FILE:-}" ] && rm -f "$_GUARD_PREFLIGHT_POLICY_FILE"
    [ "${_GUARD_PREFLIGHT_TEMPLATES_TEMP:-0}" = 1 ] && [ -f "${_GUARD_PREFLIGHT_TEMPLATES_FILE:-}" ] && rm -f "$_GUARD_PREFLIGHT_TEMPLATES_FILE"
    _GUARD_PREFLIGHT_POLICY_FILE=; _GUARD_PREFLIGHT_TEMPLATES_FILE=; _GUARD_PREFLIGHT_SOURCE=
    _GUARD_PREFLIGHT_POLICY_URL=; _GUARD_PREFLIGHT_TEMPLATES_URL=; _GUARD_PREFLIGHT_SOURCE_REASON=
    _GUARD_PREFLIGHT_POLICY_TEMP=0; _GUARD_PREFLIGHT_TEMPLATES_TEMP=0
    for _gps_item in $_gps_list; do
        _gps_pol=$(file_mktemp) || return 1
        _gps_tpl=$(file_mktemp) || { rm -f "$_gps_pol"; return 1; }
        _gps_pu=$(_guard_distribution_policy_url "$_gps_item" "$_gps_base") && \
            _gps_tu=$(_guard_distribution_templates_url "$_gps_item" "$_gps_base") || {
                rm -f "$_gps_pol" "$_gps_tpl"; continue
            }
        if fetch_http "$_gps_pu" "$_gps_pol" && guard_policy_validate_file "$_gps_pol" && \
            fetch_http "$_gps_tu" "$_gps_tpl" && guard_template_validate_file "$_gps_tpl"; then
            _GUARD_PREFLIGHT_POLICY_FILE=$_gps_pol; _GUARD_PREFLIGHT_TEMPLATES_FILE=$_gps_tpl
            _GUARD_PREFLIGHT_SOURCE=$_gps_item; _GUARD_PREFLIGHT_POLICY_URL=$_gps_pu; _GUARD_PREFLIGHT_TEMPLATES_URL=$_gps_tu
            _GUARD_PREFLIGHT_POLICY_TEMP=1; _GUARD_PREFLIGHT_TEMPLATES_TEMP=1
            return 0
        fi
        rm -f "$_gps_pol" "$_gps_tpl"
    done
    _GUARD_PREFLIGHT_SOURCE_REASON="no distribution source supplied a valid policy and template catalog"
    return 1
}

_guard_preflight_last_error() {
    _gple_l=$(tail -n 1 "$1" 2>/dev/null) || _gple_l=
    rm -f "$1"
    printf '%s\n' "${_gple_l:-$2}"
}

_guard_preflight_detect_direct() {
    [ -n "${GUARD_DIRECT_REGION:-}" ] && { _GUARD_NET_DIRECT_REGION=$GUARD_DIRECT_REGION; _GUARD_PREFLIGHT_DIRECT_REASON="provided by GUARD_DIRECT_REGION"; return 0; }
    _GUARD_NET_DIRECT_REGION=
    _gpd_e=$(file_mktemp) || return 1
    if guard_geo_detect_direct >/dev/null 2>"$_gpd_e"; then
        _GUARD_NET_DIRECT_REGION=$(guard_geo_cached_country direct 2>/dev/null) || _GUARD_NET_DIRECT_REGION=
        rm -f "$_gpd_e"
        [ -n "$_GUARD_NET_DIRECT_REGION" ] && { _GUARD_PREFLIGHT_DIRECT_REASON="direct HTTPS geo probe bypassed proxy environment"; return 0; }
    fi
    _GUARD_PREFLIGHT_DIRECT_REASON=$(_guard_preflight_last_error "$_gpd_e" "direct geo providers returned no usable country")
    return 1
}

_guard_preflight_detect_proxy() {
    _GUARD_PROXY_HEALTHY=0; _GUARD_PROXY_REGION=
    [ "$_GUARD_OC_INSTALLED" = 1 ] || { _GUARD_PREFLIGHT_PROXY_REASON="OpenClash is not installed"; return 1; }
    [ "$_GUARD_OC_RUNNING" = 1 ] || { _GUARD_PREFLIGHT_PROXY_REASON="OpenClash is not running"; return 1; }
    [ "$_GUARD_OC_HEALTHY" = 1 ] || { _GUARD_PREFLIGHT_PROXY_REASON="OpenClash runtime health probe failed"; return 1; }
    if [ -n "${GUARD_PROXY_REGION:-}" ]; then
        _GUARD_PROXY_REGION=$GUARD_PROXY_REGION; _GUARD_PROXY_HEALTHY=$(_guard_env_proxy_healthy)
        if guard_geo_discover_proxy_route; then
            _GUARD_PROXY_HEALTHY=1; _GUARD_PREFLIGHT_PROXY_REASON="provided by GUARD_PROXY_REGION; route capability discovered"
        else
            _GUARD_PREFLIGHT_PROXY_REASON="provided by GUARD_PROXY_REGION; route was not testable: ${_GUARD_GEO_ROUTE_REASON:-unavailable}"
        fi
        return 0
    fi
    guard_geo_discover_proxy_route || { _GUARD_PREFLIGHT_PROXY_REASON=${_GUARD_GEO_ROUTE_REASON:-OpenClash proxy route is unavailable}; return 1; }
    _gpp_e=$(file_mktemp) || return 1
    if guard_geo_detect_route "$_GUARD_GEO_ROUTE" >/dev/null 2>"$_gpp_e"; then
        _GUARD_PROXY_REGION=$(guard_geo_cached_country route "$_GUARD_GEO_ROUTE" 2>/dev/null) || _GUARD_PROXY_REGION=
        rm -f "$_gpp_e"
        [ -n "$_GUARD_PROXY_REGION" ] && { _GUARD_PROXY_HEALTHY=1; _GUARD_PREFLIGHT_PROXY_REASON="geo probe traversed $_GUARD_GEO_ROUTE"; return 0; }
    fi
    _GUARD_PREFLIGHT_PROXY_REASON=$(_guard_preflight_last_error "$_gpp_e" "no active OpenClash proxy route could be tested successfully")
    return 1
}

_guard_preflight_resolve_installed_pol() {
    _gp_p=$(_guard_policy_default_path)
    guard_policy_validate_file "$_gp_p" >/dev/null 2>&1 && { _GP_VAL=$_gp_p; return 0; }
    _GP_VAL=; return 1
}

_guard_preflight_resolve_installed_tpl() {
    _gp_t=$(_guard_template_catalog_path)
    guard_template_validate_file "$_gp_t" >/dev/null 2>&1 && { _GP_VAL=$_gp_t; return 0; }
    _GP_VAL=; return 1
}

guard_preflight_run() {
    guard_preflight_cleanup
    _GUARD_PREFLIGHT_COMPLETE=0; _GUARD_PREFLIGHT_SETUP_VALID=0; _GUARD_PREFLIGHT_SETUP_REASON=; _GUARD_PREFLIGHT_GUARD_INSTALLED=0
    guard_ctx_invalidate; guard_ctx_ensure_env
    [ -x "$(_guard_install_bin)" ] && _GUARD_PREFLIGHT_GUARD_INSTALLED=1
    _gpf_lp=; _gpf_lt=
    [ -n "${GUARD_POLICY_FILE:-}" ] && guard_policy_validate_file "$GUARD_POLICY_FILE" >/dev/null 2>&1 && _gpf_lp=$GUARD_POLICY_FILE
    for _gpf_c in "${GUARD_TEMPLATES_FILE:-}" "${GUARD_TEMPLATES_SOURCE:-}" "${GUARD_POLICY_FILE:+$(dirname "$GUARD_POLICY_FILE")/openclash-guard-templates.json}"; do
        [ -n "$_gpf_c" ] && guard_template_validate_file "$_gpf_c" >/dev/null 2>&1 && { _gpf_lt=$_gpf_c; break; }
    done
    if [ -n "$_gpf_lp" ] && [ -n "$_gpf_lt" ]; then
        _GUARD_PREFLIGHT_POLICY_FILE=$_gpf_lp; _GUARD_PREFLIGHT_TEMPLATES_FILE=$_gpf_lt
        _GUARD_PREFLIGHT_SOURCE=local; _GUARD_PREFLIGHT_POLICY_URL=; _GUARD_PREFLIGHT_TEMPLATES_URL=
        _GUARD_PREFLIGHT_POLICY_TEMP=0; _GUARD_PREFLIGHT_TEMPLATES_TEMP=0
    else
        guard_preflight_stage_distribution "${GUARD_DISTRIBUTION_SOURCE:-auto}" "${GUARD_POLICY_BASE_URL:-}" || true
    fi
    if [ -z "$_GUARD_PREFLIGHT_POLICY_FILE" ]; then
        if [ -n "$_gpf_lp" ]; then _GUARD_PREFLIGHT_POLICY_FILE=$_gpf_lp
        elif _guard_preflight_resolve_installed_pol; then _GUARD_PREFLIGHT_POLICY_FILE=$_GP_VAL; fi
    fi
    if [ -z "$_GUARD_PREFLIGHT_TEMPLATES_FILE" ]; then
        _guard_preflight_resolve_installed_tpl && _GUARD_PREFLIGHT_TEMPLATES_FILE=$_GP_VAL || true
    fi
    if [ -n "${GUARD_GEO_CACHE_DIR:-}" ] && [ -d "$GUARD_GEO_CACHE_DIR" ]; then
        _GUARD_PREFLIGHT_CACHE_DIR=$GUARD_GEO_CACHE_DIR; _GUARD_PREFLIGHT_CACHE_TEMP=0
    elif _gpf_gd=$(file_mktemp_dir); then
        _GUARD_PREFLIGHT_CACHE_DIR=$_gpf_gd; _GUARD_PREFLIGHT_CACHE_TEMP=1
        GUARD_GEO_CACHE_DIR=$_gpf_gd; export GUARD_GEO_CACHE_DIR
    else
        _GUARD_PREFLIGHT_DIRECT_REASON="unable to create temporary geo cache"
        _GUARD_PREFLIGHT_PROXY_REASON="unable to create temporary geo cache"
    fi
    if [ -n "$_GUARD_PREFLIGHT_POLICY_FILE" ] && [ -n "$_GUARD_PREFLIGHT_CACHE_DIR" ]; then
        _guard_preflight_detect_direct || true; _guard_preflight_detect_proxy || true
    else
        _GUARD_NET_DIRECT_REGION=; _GUARD_PROXY_REGION=
        : "${_GUARD_PREFLIGHT_DIRECT_REASON:=no validated runtime policy is available for geo providers}"
        : "${_GUARD_PREFLIGHT_PROXY_REASON:=no validated runtime policy is available for geo providers}"
    fi
    _GUARD_PREFLIGHT_TEMPLATE_IDS=; _gpf_cat=${_GUARD_PREFLIGHT_TEMPLATES_FILE:-}
    [ -n "$_gpf_cat" ] && [ -f "$_gpf_cat" ] || { _guard_preflight_resolve_installed_tpl && _gpf_cat=$_GP_VAL || _gpf_cat=; }
    if [ -z "$_gpf_cat" ]; then
        _GUARD_PREFLIGHT_TEMPLATE_REASON="no validated template catalog is available"
    elif _gpf_env=$(file_mktemp); then
        guard_env_json > "$_gpf_env"
        _GUARD_PREFLIGHT_TEMPLATE_IDS=$(guard_template_matches "$_gpf_cat" "$_gpf_env") || _GUARD_PREFLIGHT_TEMPLATE_IDS=
        rm -f "$_gpf_env"
        [ -n "$_GUARD_PREFLIGHT_TEMPLATE_IDS" ] && _GUARD_PREFLIGHT_TEMPLATE_REASON="matched against complete preflight environment" || \
            _GUARD_PREFLIGHT_TEMPLATE_REASON="validated catalog has no matching template"
    fi
    if guard_install_validate >/dev/null 2>&1; then
        _GUARD_PREFLIGHT_SETUP_VALID=1; _GUARD_PREFLIGHT_SETUP_REASON="complete runtime validated"
    elif [ -f "${_GUARD_PREFLIGHT_POLICY_FILE:-}" ] && command -v uci >/dev/null 2>&1 && \
         [ "$(uci_get_default openclash_guard.main.enabled 0 2>/dev/null || printf 0)" = 1 ]; then
        _GUARD_PREFLIGHT_SETUP_VALID=1; _GUARD_PREFLIGHT_SETUP_REASON="operational: policy loaded and Guard enabled in UCI"
    else
        _GUARD_PREFLIGHT_SETUP_REASON=${_GUARD_SETUP_INVALID_REASON:-runtime is not fully provisioned}
    fi
    _GUARD_PREFLIGHT_COMPLETE=1
}

guard_preflight_require_stage() {
    [ "${_GUARD_PREFLIGHT_COMPLETE:-0}" = 1 ] || guard_preflight_run
    [ -f "${_GUARD_PREFLIGHT_POLICY_FILE:-}" ] && [ -f "${_GUARD_PREFLIGHT_TEMPLATES_FILE:-}" ] && return 0
    cli_error "Setup requires a validated policy/template pair: ${_GUARD_PREFLIGHT_SOURCE_REASON:-unavailable}"
    return 1
}
