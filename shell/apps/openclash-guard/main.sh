#!/bin/sh
# openclash-guard CLI: lifecycle, diagnostics, templates, geo, and custom rules.
set -eu

_GUARD_JSON=0

guard_usage() {
    printf '%s\n' "usage: openclash-guard apply|reconcile|status|doctor [SERVICE]|health-check|refresh|remove|eval|template|install|uninstall|geo|rules [--json] [--yes] [--dry-run] [--policy-file FILE]"
}

_guard_prepare() {
    guard_ctx_ensure_env
    guard_policy_load "$(_guard_policy_default_path)" || return $?
    if [ -z "$_GUARD_NET_DIRECT_REGION" ]; then
        guard_geo_detect_direct >/dev/null 2>&1 || true
        _GUARD_NET_DIRECT_REGION=$(guard_geo_cached_country direct 2>/dev/null) || _GUARD_NET_DIRECT_REGION=
    fi
    if [ -z "$_GUARD_PROXY_REGION" ] && [ -n "${GUARD_GEO_ROUTE:-}" ]; then
        guard_geo_detect_route "$GUARD_GEO_ROUTE" >/dev/null 2>&1 || true
        _GUARD_PROXY_REGION=$(guard_geo_cached_country route "$GUARD_GEO_ROUTE" 2>/dev/null) || _GUARD_PROXY_REGION=
    fi
    guard_policy_refresh_state
}

_guard_prepare_readonly() {
    [ "${_GUARD_PREFLIGHT_COMPLETE:-0}" = 1 ] || guard_preflight_run
    _gpr_p=$(_guard_policy_default_path)
    [ -f "$_gpr_p" ] || [ ! -f "${_GUARD_PREFLIGHT_POLICY_FILE:-}" ] || _gpr_p=$_GUARD_PREFLIGHT_POLICY_FILE
    if guard_policy_load "$_gpr_p" >/dev/null 2>&1; then guard_policy_refresh_state; return 0; fi
    _GUARD_POLICY_STATE=uninitialized; _GUARD_POLICY_ENFORCEMENT=unavailable
    _GUARD_POLICY_STATE_REASON=runtime-policy-unavailable; _GUARD_POLICY_DEGRADED_COMPONENTS=
    return 1
}

_guard_require_setup_for_apply() {
    guard_install_validate >/dev/null 2>&1 && return 0
    if [ -n "${GUARD_POLICY_FILE:-}" ] && guard_policy_validate_file "$GUARD_POLICY_FILE" >/dev/null 2>&1 && \
       command -v uci >/dev/null 2>&1 && [ "$(uci_get_default openclash_guard.main.enabled 0 2>/dev/null || printf 0)" = 1 ]; then
        return 0
    fi
    cli_error "Apply is blocked until Setup validates: ${_GUARD_SETUP_INVALID_REASON:-runtime is incomplete}"
    return 1
}

_guard_write_batch() {
    : > "$1" || return $?
    {
        guard_kill_render || return $?
        guard_game_render || return $?
        guard_kill_render_final || return $?
    } >> "$1"
}

guard_cmd_reconcile() {
    [ "${_GUARD_PREFLIGHT_COMPLETE:-0}" = 1 ] || guard_preflight_run
    _guard_require_setup_for_apply && _guard_prepare || return $?
    [ "$_GUARD_NFT_AVAILABLE" = 1 ] || { cli_error "nft is required"; return 1; }
    guard_migrate_stale
    [ "$_GUARD_UCI_ENABLED" = 1 ] || { guard_kill_delete_table; cli_info "openclash-guard disabled"; return 0; }
    _grec_b=$(file_mktemp) || return $?
    nft_table_exists "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" && _GUARD_NFT_TABLE_EXISTS=1 || _GUARD_NFT_TABLE_EXISTS=0
    _grec_rc=0
    _guard_write_batch "$_grec_b" || _grec_rc=$?
    if [ "$_grec_rc" -eq 0 ]; then
        guard_kill_apply_batch "$_grec_b" || _grec_rc=$?
    fi
    rm -f "$_grec_b"
    [ "$_grec_rc" -eq 0 ] || return "$_grec_rc"
    cli_info "reconciled table $_GUARD_NFT_FAMILY $_GUARD_NFT_TABLE (state=$_GUARD_POLICY_STATE enforcement=$_GUARD_POLICY_ENFORCEMENT)"
}

guard_cmd_apply() { guard_cmd_reconcile; }

guard_cmd_remove() {
    cli_confirm "Remove openclash-guard nft table?" || { cli_warn "aborted"; return 1; }
    guard_ctx_ensure_env
    [ -f "$(_guard_policy_default_path)" ] && guard_policy_load "$(_guard_policy_default_path)" 2>/dev/null || true
    guard_migrate_stale; guard_kill_delete_table
    cli_info "removed openclash-guard table"
}

guard_cmd_refresh() {
    _grs=${GUARD_DISTRIBUTION_SOURCE:-auto}; _grb=${GUARD_POLICY_BASE_URL:-}; _gru=; _grtu=
    while [ "$#" -gt 0 ]; do
        case $1 in
            --source) _grs=$2; shift 2 ;; --base-url) _grb=$2; shift 2 ;;
            --policy-url) _gru=$2; shift 2 ;; --templates-url) _grtu=$2; shift 2 ;;
            *) cli_error "unknown refresh option: $1"; return 2 ;;
        esac
    done
    if [ -n "$_gru" ] || [ -n "$_grtu" ]; then
        [ -n "$_gru" ] && [ -n "$_grtu" ] || { cli_error "--policy-url and --templates-url must be supplied together"; return 2; }
        _grp=$(file_mktemp) && _grt=$(file_mktemp) || { rm -f "${_grp:-}" "${_grt:-}"; return 1; }
        if ! fetch_http "$_gru" "$_grp" || ! guard_policy_validate_file "$_grp" || \
           ! fetch_http "$_grtu" "$_grt" || ! guard_template_validate_file "$_grt"; then
            rm -f "$_grp" "$_grt"; cli_error "refresh failed; keeping the installed runtime pair"; return 1
        fi
        _GUARD_PREFLIGHT_POLICY_FILE=$_grp; _GUARD_PREFLIGHT_TEMPLATES_FILE=$_grt
        _GUARD_PREFLIGHT_POLICY_TEMP=1; _GUARD_PREFLIGHT_TEMPLATES_TEMP=1; _GUARD_PREFLIGHT_SOURCE=override
        _GUARD_PREFLIGHT_POLICY_URL=$_gru; _GUARD_PREFLIGHT_TEMPLATES_URL=$_grtu
    elif ! guard_preflight_stage_distribution "$_grs" "$_grb"; then
        cli_error "refresh failed; keeping the installed runtime pair: $_GUARD_PREFLIGHT_SOURCE_REASON"; return 1
    fi
    _gd=$(_guard_policy_default_path); _gdir=$(dirname "$_gd")
    [ -d "$_gdir" ] || { cli_error "policy directory missing: $_gdir"; return 1; }
    _gtd="$_gdir/openclash-guard-templates.json"
    if ! file_atomic_replace "$_gd" "$_GUARD_PREFLIGHT_POLICY_FILE" || ! file_atomic_replace "$_gtd" "$_GUARD_PREFLIGHT_TEMPLATES_FILE"; then
        cli_error "refresh failed while publishing the validated runtime pair"; return 1
    fi
    json_cache_clear; GUARD_POLICY_FILE=$_gd; GUARD_TEMPLATES_FILE=$_gtd
    guard_policy_validate_file "$_gd" && guard_template_validate_file "$_gtd" || { cli_error "published runtime pair failed post-write validation"; return 1; }
    _guard_distribution_record "$_GUARD_PREFLIGHT_SOURCE" "$_GUARD_PREFLIGHT_POLICY_URL" "$_GUARD_PREFLIGHT_TEMPLATES_URL" || return $?
    cli_success "runtime policy and template catalog refreshed; Apply remains pending"
}

guard_status_json_extra() {
    printf ',"runtime":{"source":"%s"},"distribution":{"selectedSource":"%s"},"rules":{"activation":"%s"},"firewall":{"table":"%s"}' \
        "$(_guard_env_json_string "$(guard_runtime_source)")" "$(_guard_env_json_string "$(_guard_distribution_selected_or_none)")" \
        "$(_guard_env_json_string "$(guard_overlay_activation)")" "$(_guard_env_json_string "$(guard_firewall_table_state)")"
}

guard_doctor_json_extra() {
    [ -n "${_guard_doctor_service:-}" ] || return 0
    printf ',"dependencies":{'; _f=1
    _deps=$(json_keys "$_GUARD_POLICY_FILE" "services.$_guard_doctor_service.dependencies" 2>/dev/null) || _deps=
    for _d in $_deps; do
        _base="services.$_guard_doctor_service.dependencies.$_d"
        _req=$(json_get "$_GUARD_POLICY_FILE" "$_base.required" 2>/dev/null) || _req=true; _st=PASS
        if [ "$_req" = true ]; then
            _h=$(json_get "${GUARD_DEPENDENCY_STATUS_FILE:-}" "$_base.healthy" 2>/dev/null) || _h=unknown
            _c=$(json_get "${GUARD_DEPENDENCY_STATUS_FILE:-}" "$_base.routeCompatible" 2>/dev/null) || _c=true
            if [ "$_h" = false ] || [ "$_c" = false ]; then _st=FAIL; elif [ "$_h" = unknown ]; then _st=UNKNOWN; fi
        fi
        [ "$_f" = 1 ] && _f=0 || printf ','
        printf '"%s":{"status":"%s","required":%s}' "$(_guard_env_json_string "$_d")" "$_st" "$_req"
    done
    printf '}'
}

guard_cmd_status() {
    _guard_prepare_readonly || true
    if [ "$_GUARD_JSON" = 1 ]; then
        _gsj=$(guard_env_json); printf '%s,' "${_gsj%?}"
        guard_policy_json_extra; guard_status_json_extra; guard_doctor_json_extra; printf '}\n'; return 0
    fi
    cli_section "openclash-guard status"
    for _k in openclash.installed openclash.enabled openclash.running openclash.healthy dns.backend dns.domainSetBackend \
        network.directRegion proxy.region proxy.route proxy.healthy gaming.clients.count nft.available; do
        cli_kv "$_k" "$(guard_env_get "$_k")"
        [ "$_k" = network.directRegion ] && [ -z "$_GUARD_NET_DIRECT_REGION" ] && cli_kv network.directRegionReason "$(guard_env_get network.directRegionReason)" || true
        [ "$_k" = proxy.region ] && [ -z "$_GUARD_PROXY_REGION" ] && cli_kv proxy.regionReason "$(guard_env_get proxy.regionReason)" || true
    done
    cli_kv state "$_GUARD_POLICY_STATE"
    [ -z "$_GUARD_POLICY_STATE_REASON" ] || cli_kv state.reason "$_GUARD_POLICY_STATE_REASON"
    [ -z "$_GUARD_POLICY_DEGRADED_COMPONENTS" ] || cli_kv state.degradedComponents "$_GUARD_POLICY_DEGRADED_COMPONENTS"
    cli_kv enforcement "$_GUARD_POLICY_ENFORCEMENT"; cli_kv firewall.table "$(guard_firewall_table_state)"
    cli_kv rules.activation "$(guard_overlay_activation)"; cli_kv runtime.source "$(guard_runtime_source)"
    cli_kv distribution.selectedSource "$(_guard_distribution_selected_or_none)"
}

guard_cmd_doctor() {
    _guard_doctor_service=
    while [ "$#" -gt 0 ]; do
        case $1 in --json) _GUARD_JSON=1; shift ;; --yes) shift ;;
            *) [ -z "$_guard_doctor_service" ] || { cli_error "unknown doctor option: $1"; return 2; }; _guard_doctor_service=$1; shift ;;
        esac
    done
    guard_cmd_status
    [ "$_GUARD_JSON" != 1 ] || return 0
    cli_section "doctor"
    for _k in dns.dnsmasqEnabled dns.dnsmasqRunning dns.adguardhomeEnabled dns.adguardhomeRunning; do cli_kv "$_k" "$(guard_env_get "$_k")"; done
    [ "$_GUARD_DNS_BACKEND" = adguardhome ] && cli_info "AdGuard Home owns DNS; dnsmasq will not be enabled, started, or restarted"
    [ "$_GUARD_DNS_DOMAIN_SET" = unavailable ] && guard_policy_needs_failclosed 2>/dev/null && \
        cli_warn "domain-set backend unavailable; fail-closed enforcement=reject (not fail-open)"
    cli_info "gaming bypass never matches protected UDP ports (including 443)"
    [ -n "$_guard_doctor_service" ] || return 0
    json_has "$_GUARD_POLICY_FILE" "services.$_guard_doctor_service" || { cli_error "unknown service: $_guard_doctor_service"; return 2; }
    cli_section "$_guard_doctor_service dependency check"
    _gdd=$(json_keys "$_GUARD_POLICY_FILE" "services.$_guard_doctor_service.dependencies" 2>/dev/null) || _gdd=
    [ -n "$_gdd" ] || { cli_info "no configured dependencies"; return 0; }
    for _d in $_gdd; do
        _b="services.$_guard_doctor_service.dependencies.$_d"
        _h_host=$(json_get "$_GUARD_POLICY_FILE" "$_b.host") || _h_host=
        _role=$(json_get "$_GUARD_POLICY_FILE" "$_b.role") || _role=
        _req=$(json_get "$_GUARD_POLICY_FILE" "$_b.required") || _req=false
        _rp=$(json_get "$_GUARD_POLICY_FILE" "$_b.routePolicy") || _rp=
        _pth=$(json_get "$_GUARD_POLICY_FILE" "$_b.path") || _pth=/
        _mg=$(json_get "$_GUARD_POLICY_FILE" "$_b.matcher.availableGranularity") || _mg=host
        _ms=$(json_get "$_GUARD_POLICY_FILE" "$_b.matcher.scopeExpansion") || _ms=false
        _st=PASS
        if [ "$_req" = true ]; then
            _hl=$(json_get "${GUARD_DEPENDENCY_STATUS_FILE:-}" "$_b.healthy" 2>/dev/null) || _hl=unknown
            _cp=$(json_get "${GUARD_DEPENDENCY_STATUS_FILE:-}" "$_b.routeCompatible" 2>/dev/null) || _cp=true
            if [ "$_hl" = false ] || [ "$_cp" = false ]; then _st=FAIL; elif [ "$_hl" = unknown ]; then _st=UNKNOWN; fi
        fi
        printf '  %s [%s] %s\n' "$_d" "$_st" "$_h_host"
        cli_kv role "$_role"; cli_kv required "$_req"; cli_kv routePolicy "$_rp"; cli_kv path "$_pth"; cli_kv matcher "$_mg"
        [ "$_ms" = true ] && cli_warn "host matcher broadens path scope; explicit approval required" || true
    done
}

guard_cmd_geo() {
    _s=${1:-}; [ "$#" -gt 0 ] && shift
    case $_s in
        direct) _guard_prepare_readonly || true; guard_geo_detect_direct ;;
        route)
            [ -n "${1:-}" ] || { cli_error "usage: openclash-guard geo route <id>"; return 2; }
            _guard_prepare_readonly || true
            [ -n "${_GUARD_GEO_PROXY_URL:-}" ] || guard_geo_discover_proxy_route || { cli_error "${_GUARD_GEO_ROUTE_REASON:-OpenClash proxy route is unavailable}"; return 1; }
            guard_geo_detect_route "$1"
            ;;
        *) printf '%s\n' "usage: openclash-guard geo direct|route <id>" >&2; return 2 ;;
    esac
}

guard_cmd_eval() {
    _es=; _epr=udp; _esp=; _edp=; _esr=; _eds=
    while [ "$#" -gt 0 ]; do
        case $1 in
            --service) _es=$2; shift 2 ;; --proto) _epr=$2; shift 2 ;; --sport) _esp=$2; shift 2 ;;
            --dport) _edp=$2; shift 2 ;; --src) _esr=$2; shift 2 ;; --dest) _eds=$2; shift 2 ;;
            *) cli_die "unknown eval option: $1" 2 ;;
        esac
    done
    _guard_prepare || return $?
    _ev=$(guard_policy_eval "$_es" "$_epr" "$_edp" "$_esr" "$_eds" "$_esp")
    if [ "$_GUARD_JSON" = 1 ]; then
        printf '{"verdict":"%s","service":"%s","proto":"%s","sport":"%s","dport":"%s","src":"%s","dest":"%s"}\n' \
            "$(_guard_env_json_string "$_ev")" "$(_guard_env_json_string "$_es")" "$(_guard_env_json_string "$_epr")" \
            "$(_guard_env_json_string "$_esp")" "$(_guard_env_json_string "$_edp")" "$(_guard_env_json_string "$_esr")" "$(_guard_env_json_string "$_eds")"
        return 0
    fi
    printf '%s\n' "$_ev"
}

_guard_cmd_needs_lock() {
    case $1 in
        status|doctor|health-check|eval|geo) return 1 ;;
        rules) case ${2:-} in list) return 1 ;; sync) case ${3:-} in list|watch) return 1 ;; esac ;; esac ;;
        template) [ "${2:-}" = apply ] || return 1 ;;
    esac
}

_guard_dispatch() {
    _gdisp_c=${1:-}; [ -n "$_gdisp_c" ] || return 2; shift
    _guard_cmd_needs_lock "$_gdisp_c" "${1:-}" "${2:-}" && { _guard_lock_acquire || return $?; }
    trap guard_ctx_cleanup EXIT INT TERM
    _gdisp_rc=0
    case $_gdisp_c in
        apply) guard_cmd_apply || _gdisp_rc=$? ;; reconcile) guard_cmd_reconcile || _gdisp_rc=$? ;;
        status) guard_cmd_status || _gdisp_rc=$? ;; doctor) guard_cmd_doctor "$@" || _gdisp_rc=$? ;;
        health-check) guard_health_check_run "$@" || _gdisp_rc=$? ;; refresh) guard_cmd_refresh "$@" || _gdisp_rc=$? ;;
        remove) guard_cmd_remove || _gdisp_rc=$? ;; eval) guard_cmd_eval "$@" || _gdisp_rc=$? ;;
        template) guard_cmd_template "$@" || _gdisp_rc=$? ;; install) guard_cmd_install "$@" || _gdisp_rc=$? ;;
        uninstall) guard_cmd_uninstall "$@" || _gdisp_rc=$? ;; geo) guard_cmd_geo "$@" || _gdisp_rc=$? ;;
        rules) guard_cmd_rules "$@" || _gdisp_rc=$? ;; *) guard_usage >&2; _gdisp_rc=2 ;;
    esac
    case $_gdisp_c in apply|reconcile|refresh|remove|install|uninstall|rules|template) guard_ctx_invalidate ;; esac
    _guard_lock_release; trap - EXIT INT TERM
    return "$_gdisp_rc"
}

main() {
    _GUARD_JSON=0; _gc=
    if [ "$#" -eq 0 ]; then
        cli_has_controlling_tty && { guard_menu; return $?; }
        cli_error "no controlling terminal; pass a subcommand for headless use"; guard_usage >&2; return 2
    fi
    while [ "$#" -gt 0 ]; do
        case $1 in
            --json) _GUARD_JSON=1; shift ;; --yes|-y) cli_set_assume_yes 1; shift ;; --dry-run) GUARD_DRY_RUN=1; shift ;;
            --policy-file) GUARD_POLICY_FILE=$2; shift 2 ;; -h|--help) guard_usage; return 0 ;;
            apply|reconcile|status|doctor|health-check|refresh|remove|eval|template|install|uninstall|geo|rules)
                [ -z "$_gc" ] || break; _gc=$1; shift ;;
            *) [ -n "$_gc" ] && break; cli_die "unknown argument: $1" 2 ;;
        esac
    done
    [ -n "$_gc" ] || { guard_usage >&2; return 2; }
    _guard_dispatch "$_gc" "$@"
}

main "$@"
