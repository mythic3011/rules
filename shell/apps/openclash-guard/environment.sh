#!/bin/sh
# Read-only normalized environment model for openclash-guard.
# Prefix: guard_env_
set -eu

_GUARD_OC_INSTALLED=0; _GUARD_OC_ENABLED=0; _GUARD_OC_RUNNING=0; _GUARD_OC_HEALTHY=0
_GUARD_DNS_BACKEND=none; _GUARD_DNS_MSQ_ENABLED=0; _GUARD_DNS_MSQ_RUNNING=0
_GUARD_DNS_AGH_ENABLED=0; _GUARD_DNS_AGH_RUNNING=0; _GUARD_DNS_DOMAIN_SET=unavailable
_GUARD_NET_IPV6=0; _GUARD_NET_DIRECT_REGION=; _GUARD_PROXY_HEALTHY=0; _GUARD_PROXY_REGION=
_GUARD_GAME_CLIENTS=0; _GUARD_GAME_CLIENT_ITEMS=; _GUARD_GAME_BLANKET=0
_GUARD_NFT_AVAILABLE=0; _GUARD_DEPENDENCY_FAILURE=0

_guard_env_dependency_failed() {
    _ged_svc=${GUARD_SERVICE_ID:-}; _ged_file=${GUARD_DEPENDENCY_STATUS_FILE:-}
    [ -n "$_ged_svc" ] && [ -f "$_ged_file" ] || return 1
    _ged_deps=$(json_keys "$_ged_file" "services.$_ged_svc.dependencies" 2>/dev/null) || return 1
    for _ged_d in $_ged_deps; do
        _ged_req=$(json_get "$_ged_file" "services.$_ged_svc.dependencies.$_ged_d.required" 2>/dev/null) || _ged_req=true
        [ "$_ged_req" = true ] || continue
        _ged_h=$(json_get "$_ged_file" "services.$_ged_svc.dependencies.$_ged_d.healthy" 2>/dev/null) || _ged_h=unknown
        _ged_c=$(json_get "$_ged_file" "services.$_ged_svc.dependencies.$_ged_d.routeCompatible" 2>/dev/null) || _ged_c=true
        { [ "$_ged_h" = false ] || [ "$_ged_c" = false ]; } && return 0
    done
    return 1
}

_guard_env_json_bool() { [ "$1" = 1 ] && printf 'true' || printf 'false'; }

_guard_json_esc_into() {
    case ${2-} in
        *[!A-Za-z0-9_./:@+=,-]*)
            if command -v json_escape >/dev/null 2>&1; then _gje_q=$(json_escape "$2"); _gje_q=${_gje_q#\"}; _gje_q=${_gje_q%\"}; eval "$1=\$_gje_q"
            else _gje_q=$(_guard_env_json_string "$2"); eval "$1=\$_gje_q"; fi
            ;;
        *) eval "$1=\${2-}" ;;
    esac
}

_guard_env_json_string() {
    case ${1-} in *[!A-Za-z0-9_./:@+=,-]*) ;; *) printf '%s' "${1-}"; return 0 ;; esac
    printf '%s' "$1" | awk 'BEGIN{ORS=""}{gsub(/\\/,"\\\\");gsub(/"/,"\\\"");gsub(/\t/,"\\t");print}'
}

_guard_env_oc_probe_healthy() {
    case ${GUARD_OPENCLASH_HEALTHY:-} in
        1|true|TRUE|yes|YES|on|ON) return 0 ;;
        0|false|FALSE|no|NO|off|OFF) return 1 ;;
    esac
    _gep_pidf=${GUARD_OPENCLASH_PID_FILE:-/tmp/etc/openclash/clash.pid}
    if [ -f "$_gep_pidf" ]; then
        _gep_pid=$(cat "$_gep_pidf" 2>/dev/null) || _gep_pid=
        case $_gep_pid in ''|*[!0-9]*) ;; *) kill -0 "$_gep_pid" 2>/dev/null && return 0 ;; esac
    fi
    for _gep_if in ${GUARD_OPENCLASH_TUN_IFACES:-utun Meta utun0}; do [ -e "/sys/class/net/$_gep_if" ] && return 0; done
    return 1
}

_guard_env_proxy_healthy() {
    case ${GUARD_PROXY_HEALTHY:-} in
        1|true|TRUE|yes|YES|on|ON) printf '1\n'; return 0 ;;
        0|false|FALSE|no|NO|off|OFF) printf '0\n'; return 0 ;;
    esac
    [ "$_GUARD_OC_HEALTHY" = 1 ] && printf '1\n' || printf '0\n'
}

guard_env_detect() {
    _GUARD_OC_INSTALLED=0; _GUARD_OC_ENABLED=0; _GUARD_OC_RUNNING=0; _GUARD_OC_HEALTHY=0
    if svc_exists openclash; then
        _GUARD_OC_INSTALLED=1
        svc_enabled openclash && _GUARD_OC_ENABLED=1
        svc_running openclash && _GUARD_OC_RUNNING=1
    fi
    [ "$_GUARD_OC_RUNNING" = 1 ] && _guard_env_oc_probe_healthy && _GUARD_OC_HEALTHY=1
    guard_dns_detect
    case ${GUARD_IPV6:-} in
        1|true|TRUE|yes|YES|on|ON) _GUARD_NET_IPV6=1 ;;
        0|false|FALSE|no|NO|off|OFF) _GUARD_NET_IPV6=0 ;;
        *) [ -s /proc/net/if_inet6 ] && _GUARD_NET_IPV6=1 || _GUARD_NET_IPV6=0 ;;
    esac
    if [ -n "${GUARD_DIRECT_REGION:-}" ]; then _GUARD_NET_DIRECT_REGION=$GUARD_DIRECT_REGION
    else _GUARD_NET_DIRECT_REGION=$(guard_geo_cached_country direct 2>/dev/null) || _GUARD_NET_DIRECT_REGION=; fi
    case ${GUARD_PROXY_HEALTHY:-} in
        1|true|TRUE|yes|YES|on|ON) _GUARD_PROXY_HEALTHY=1 ;;
        0|false|FALSE|no|NO|off|OFF) _GUARD_PROXY_HEALTHY=0 ;;
        *) _GUARD_PROXY_HEALTHY=$_GUARD_OC_HEALTHY ;;
    esac
    if [ -n "${GUARD_PROXY_REGION:-}" ]; then _GUARD_PROXY_REGION=$GUARD_PROXY_REGION
    elif [ -n "${GUARD_GEO_ROUTE:-}" ]; then _GUARD_PROXY_REGION=$(guard_geo_cached_country route "$GUARD_GEO_ROUTE" 2>/dev/null) || _GUARD_PROXY_REGION=
    else _GUARD_PROXY_REGION=; fi
    _GUARD_GAME_CLIENTS=0; _GUARD_GAME_CLIENT_ITEMS=; _GUARD_GAME_BLANKET=0
    if command -v uci >/dev/null 2>&1; then
        command -v uci_preload >/dev/null 2>&1 && uci_preload openclash_guard || true
        _ge_items=$(uci_get_list openclash_guard.udp.src_ip 2>/dev/null) || _ge_items=
        for _ge_i in $_ge_items; do
            [ -n "$_ge_i" ] || continue
            _GUARD_GAME_CLIENTS=$((_GUARD_GAME_CLIENTS + 1))
            _GUARD_GAME_CLIENT_ITEMS=${_GUARD_GAME_CLIENT_ITEMS:+${_GUARD_GAME_CLIENT_ITEMS} }$_ge_i
        done
        _GUARD_GAME_BLANKET=$(uci_get_bool openclash_guard.udp.blanket_udp_bypass 0 2>/dev/null) || _GUARD_GAME_BLANKET=0
    fi
    case ${GUARD_GAMING_BLANKET:-} in
        1|true|TRUE|yes|YES|on|ON) _GUARD_GAME_BLANKET=1 ;;
        0|false|FALSE|no|NO|off|OFF) _GUARD_GAME_BLANKET=0 ;;
    esac
    command -v nft >/dev/null 2>&1 && _GUARD_NFT_AVAILABLE=1 || _GUARD_NFT_AVAILABLE=0
    case ${GUARD_DEPENDENCY_FAILED:-} in 1|true|TRUE|yes|YES|on|ON) _GUARD_DEPENDENCY_FAILURE=1 ;; *) _GUARD_DEPENDENCY_FAILURE=0 ;; esac
    _guard_env_dependency_failed && _GUARD_DEPENDENCY_FAILURE=1 || true
}

guard_env_get() {
    case ${1:-} in
        openclash.installed) printf '%s\n' "$_GUARD_OC_INSTALLED" ;;
        openclash.enabled) printf '%s\n' "$_GUARD_OC_ENABLED" ;;
        openclash.running) printf '%s\n' "$_GUARD_OC_RUNNING" ;;
        openclash.healthy) printf '%s\n' "$_GUARD_OC_HEALTHY" ;;
        dns.backend) printf '%s\n' "$_GUARD_DNS_BACKEND" ;;
        dns.dnsmasqEnabled) printf '%s\n' "$_GUARD_DNS_MSQ_ENABLED" ;;
        dns.dnsmasqRunning) printf '%s\n' "$_GUARD_DNS_MSQ_RUNNING" ;;
        dns.adguardhomeEnabled) printf '%s\n' "$_GUARD_DNS_AGH_ENABLED" ;;
        dns.adguardhomeRunning) printf '%s\n' "$_GUARD_DNS_AGH_RUNNING" ;;
        dns.domainSetBackend) printf '%s\n' "$_GUARD_DNS_DOMAIN_SET" ;;
        network.ipv6) printf '%s\n' "$_GUARD_NET_IPV6" ;;
        network.directRegion) printf '%s\n' "$_GUARD_NET_DIRECT_REGION" ;;
        network.directRegionReason) printf '%s\n' "${_GUARD_PREFLIGHT_DIRECT_REASON:-}" ;;
        proxy.healthy) printf '%s\n' "$_GUARD_PROXY_HEALTHY" ;;
        proxy.region) printf '%s\n' "$_GUARD_PROXY_REGION" ;;
        proxy.regionReason) printf '%s\n' "${_GUARD_PREFLIGHT_PROXY_REASON:-}" ;;
        proxy.route) printf '%s\n' "${_GUARD_GEO_ROUTE:-}" ;;
        gaming.clients.count) printf '%s\n' "$_GUARD_GAME_CLIENTS" ;;
        gaming.clients.items) printf '%s\n' "$_GUARD_GAME_CLIENT_ITEMS" ;;
        gaming.blanketUdpBypassDetected) printf '%s\n' "$_GUARD_GAME_BLANKET" ;;
        nft.available) printf '%s\n' "$_GUARD_NFT_AVAILABLE" ;;
        dependency.requiredFailure) printf '%s\n' "$_GUARD_DEPENDENCY_FAILURE" ;;
        *) printf '%s\n' "guard_env_get: unknown key: ${1:-}" >&2; return 2 ;;
    esac
}

guard_env_json() {
    [ "$_GUARD_DEPENDENCY_FAILURE" = 1 ] && _b_df=true || _b_df=false
    [ "$_GUARD_OC_INSTALLED" = 1 ] && _b_oi=true || _b_oi=false
    [ "$_GUARD_OC_ENABLED" = 1 ] && _b_oe=true || _b_oe=false
    [ "$_GUARD_OC_RUNNING" = 1 ] && _b_or=true || _b_or=false
    [ "$_GUARD_OC_HEALTHY" = 1 ] && _b_oh=true || _b_oh=false
    [ "$_GUARD_DNS_MSQ_ENABLED" = 1 ] && _b_dme=true || _b_dme=false
    [ "$_GUARD_DNS_MSQ_RUNNING" = 1 ] && _b_dmr=true || _b_dmr=false
    [ "$_GUARD_DNS_AGH_ENABLED" = 1 ] && _b_dae=true || _b_dae=false
    [ "$_GUARD_DNS_AGH_RUNNING" = 1 ] && _b_dar=true || _b_dar=false
    [ "$_GUARD_NET_IPV6" = 1 ] && _b_v6=true || _b_v6=false
    [ "$_GUARD_PROXY_HEALTHY" = 1 ] && _b_ph=true || _b_ph=false
    [ "$_GUARD_GAME_BLANKET" = 1 ] && _b_gb=true || _b_gb=false
    [ "$_GUARD_NFT_AVAILABLE" = 1 ] && _b_na=true || _b_na=false
    _guard_json_esc_into _s_dbe "$_GUARD_DNS_BACKEND"; _guard_json_esc_into _s_dds "$_GUARD_DNS_DOMAIN_SET"
    _guard_json_esc_into _s_ndr "$_GUARD_NET_DIRECT_REGION"; _guard_json_esc_into _s_ndrr "${_GUARD_PREFLIGHT_DIRECT_REASON:-}"
    _guard_json_esc_into _s_pr "$_GUARD_PROXY_REGION"; _guard_json_esc_into _s_prr "${_GUARD_PREFLIGHT_PROXY_REASON:-}"
    _guard_json_esc_into _s_prt "${_GUARD_GEO_ROUTE:-}"
    _ji_arr='['; _ji_f=1
    for _ji in $_GUARD_GAME_CLIENT_ITEMS; do
        [ -n "$_ji" ] || continue
        _guard_json_esc_into _ji_e "$_ji"
        [ "$_ji_f" = 1 ] && _ji_f=0 || _ji_arr="${_ji_arr},"
        _ji_arr="${_ji_arr}\"${_ji_e}\""
    done
    _ji_arr="${_ji_arr}]"
    printf '{"dependency":{"requiredFailure":%s},"openclash":{"installed":%s,"enabled":%s,"running":%s,"healthy":%s},"dns":{"backend":"%s","dnsmasqEnabled":%s,"dnsmasqRunning":%s,"adguardhomeEnabled":%s,"adguardhomeRunning":%s,"domainSetBackend":"%s"},"network":{"ipv6":%s,"directRegion":"%s","directRegionReason":"%s"},"proxy":{"healthy":%s,"region":"%s","regionReason":"%s","route":"%s"},"gaming":{"clients":{"count":%s,"items":%s},"blanketUdpBypassDetected":%s},"nft":{"available":%s}}\n' \
        "$_b_df" "$_b_oi" "$_b_oe" "$_b_or" "$_b_oh" "$_s_dbe" "$_b_dme" "$_b_dmr" "$_b_dae" "$_b_dar" "$_s_dds" \
        "$_b_v6" "$_s_ndr" "$_s_ndrr" "$_b_ph" "$_s_pr" "$_s_prr" "$_s_prt" "$_GUARD_GAME_CLIENTS" "$_ji_arr" "$_b_gb" "$_b_na"
}
