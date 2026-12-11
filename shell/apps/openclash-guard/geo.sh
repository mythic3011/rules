#!/bin/sh
# Geo provider lookup with timeout, fallback, cache, and last-known-good.
# Prefix: guard_geo_
set -eu

_GUARD_GEO_PROXY_URL=; _GUARD_GEO_PROXY_AUTH=; _GUARD_GEO_ROUTE=; _GUARD_GEO_ROUTE_REASON=

_guard_geo_json_string() {
    case ${1-} in *[!A-Za-z0-9_./:@+=,-]*) ;; *) printf '%s' "${1-}"; return 0 ;; esac
    printf '%s' "$1" | awk 'BEGIN{ORS=""}{gsub(/\\/,"\\\\");gsub(/"/,"\\\"");gsub(/\t/,"\\t");print}'
}

_guard_geo_is_int() { case ${1:-} in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }
_guard_geo_valid_port() { _guard_geo_is_int "${1:-}" && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }

_guard_geo_cache_path() {
    _gd=${GUARD_GEO_CACHE_DIR:-${GUARD_STATE_DIR:-/etc/openclash-guard}/geo}
    case ${1:-} in
        direct) printf '%s/direct.json\n' "$_gd" ;;
        route)
            _gs=$(printf '%s' "${2:-}" | tr -c 'A-Za-z0-9_-' '_')
            [ -n "$_gs" ] && [ "$_gs" != "_" ] || { printf '%s\n' "guard_geo: invalid route id" >&2; return 2; }
            printf '%s/route-%s.json\n' "$_gd" "$_gs"
            ;;
        *) printf '%s\n' "guard_geo: unknown cache kind: ${1:-}" >&2; return 2 ;;
    esac
}

_guard_geo_uci_get() {
    if command -v uci_get_var >/dev/null 2>&1; then uci_get_var "$1" "$2" "$3" 2>/dev/null || eval "$1=\$3"
    else _gu=$(uci_get_default "$2" "$3" 2>/dev/null || printf '%s' "$3"); eval "$1=\$_gu"; fi
}

guard_geo_discover_proxy_route() {
    _GUARD_GEO_PROXY_URL=; _GUARD_GEO_PROXY_AUTH=; _GUARD_GEO_ROUTE=; _GUARD_GEO_ROUTE_REASON=
    if [ -n "${GUARD_OPENCLASH_PROXY_URL:-}" ]; then
        case $GUARD_OPENCLASH_PROXY_URL in
            http://*|https://*|socks5://*|socks5h://*)
                _GUARD_GEO_PROXY_URL=$GUARD_OPENCLASH_PROXY_URL; _GUARD_GEO_ROUTE=${GUARD_GEO_ROUTE:-openclash-override}
                _GUARD_GEO_PROXY_AUTH=${GUARD_OPENCLASH_PROXY_AUTH:-}; return 0 ;;
            *) _GUARD_GEO_ROUTE_REASON="GUARD_OPENCLASH_PROXY_URL is not a supported proxy URL"; return 1 ;;
        esac
    fi
    command -v uci >/dev/null 2>&1 || { _GUARD_GEO_ROUTE_REASON="OpenClash proxy listener cannot be discovered because uci is unavailable"; return 1; }
    command -v uci_preload >/dev/null 2>&1 && uci_preload openclash || true
    _guard_geo_uci_get _ggp openclash.config.mixed_port ""
    _ggk=mixed
    _guard_geo_valid_port "$_ggp" || { _guard_geo_uci_get _ggp openclash.config.http_port ""; _ggk=http; }
    _guard_geo_valid_port "$_ggp" || { _GUARD_GEO_ROUTE_REASON="OpenClash has no valid mixed_port or http_port in UCI"; return 1; }
    _GUARD_GEO_PROXY_URL="http://127.0.0.1:${_ggp}"; _GUARD_GEO_ROUTE="openclash-${_ggk}-${_ggp}"
    _guard_geo_uci_get _gga 'openclash.@authentication[0].enabled' 0
    if [ "$_gga" = 1 ]; then
        _guard_geo_uci_get _ggu 'openclash.@authentication[0].username' ""
        _guard_geo_uci_get _ggpw 'openclash.@authentication[0].password' ""
        [ -n "$_ggu" ] && [ -n "$_ggpw" ] || {
            _GUARD_GEO_ROUTE_REASON="OpenClash proxy authentication is enabled but credentials are incomplete"
            _GUARD_GEO_PROXY_URL=; _GUARD_GEO_ROUTE=; return 1
        }
        _GUARD_GEO_PROXY_AUTH="${_ggu}:${_ggpw}"
    fi
}

_guard_geo_print() {
    printf '{"ip":"%s","country":"%s"' "$(_guard_geo_json_string "$1")" "$(_guard_geo_json_string "$2")"
    _guard_geo_is_int "$3" && printf ',"asn":%s' "$3"
    printf ',"provider":"%s"}\n' "$(_guard_geo_json_string "$4")"
}

_guard_geo_emit_file() {
    _ggef_c=$(json_get "$1" country 2>/dev/null) || _ggef_c=
    [ -n "$_ggef_c" ] || return 1
    _guard_geo_print "$(json_get "$1" ip 2>/dev/null || true)" "$_ggef_c" \
        "$(json_get "$1" asn 2>/dev/null || true)" "$(json_get "$1" provider 2>/dev/null || true)"
}

guard_geo_cached_country() {
    _ggc_p=$(_guard_geo_cache_path "${1:-direct}" "${2:-}") || return $?
    [ -f "$_ggc_p" ] && json_get "$_ggc_p" country
}

guard_geo_lookup() {
    _ggl_kind=${1:-direct}; _ggl_route=${2:-}
    _ggl_cache=$(_guard_geo_cache_path "$_ggl_kind" "$_ggl_route") || return $?
    if [ -f "$_ggl_cache" ]; then
        _ggl_f=$(json_get "$_ggl_cache" fetchedAt 2>/dev/null) || _ggl_f=
        _ggl_t=$(json_get "$_ggl_cache" ttlSeconds 2>/dev/null) || _ggl_t=300
        if _guard_geo_is_int "$_ggl_f" && _guard_geo_is_int "$_ggl_t"; then
            _ggl_age=$(($(date +%s) - _ggl_f))
            [ "$_ggl_age" -ge 0 ] && [ "$_ggl_age" -le "$_ggl_t" ] && { _guard_geo_emit_file "$_ggl_cache"; return $?; }
        fi
    fi
    _ggl_pf=${_GUARD_PREFLIGHT_POLICY_FILE:-${_GUARD_POLICY_FILE:-$(_guard_policy_default_path)}}
    [ -f "$_ggl_pf" ] || { [ -f "$_ggl_cache" ] && { _guard_geo_emit_file "$_ggl_cache"; return $?; }; printf '%s\n' "guard_geo: policy file missing" >&2; return 1; }
    _ggl_i=0; _ggl_ok=0
    while json_has "$_ggl_pf" "geoProviders.${_ggl_i}"; do
        _gid=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.id") || _gid=
        _gurl=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.url") || _gurl=
        _gto=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.timeoutSeconds") || _gto=3
        _gttl=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.cacheTtlSeconds") || _gttl=300
        _gipf=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.fields.ip") || _gipf=ip
        _gccf=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.fields.country") || _gccf=country
        _gasnf=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.fields.asn") || _gasnf=
        _ggl_i=$((_ggl_i + 1))
        [ -n "$_gurl" ] || continue
        _guard_geo_is_int "$_gto" || _gto=3
        _gtmp=$(file_mktemp) || return 1; _grc=0
        case $_ggl_kind in
            direct) fetch_http_direct "$_gurl" "$_gtmp" "$_gto" || _grc=$? ;;
            route)
                [ -n "${_GUARD_GEO_PROXY_URL:-}" ] || { printf '%s\n' "guard_geo: proxy route is not available" >&2; rm -f "$_gtmp"; return 1; }
                fetch_http_proxy "$_gurl" "$_gtmp" "$_GUARD_GEO_PROXY_URL" "$_gto" "${_GUARD_GEO_PROXY_AUTH:-}" || _grc=$?
                ;;
        esac
        if [ "$_grc" -ne 0 ] || ! json_load "$_gtmp"; then rm -f "$_gtmp"; continue; fi
        _gip=$(json_get "$_gtmp" "$_gipf" 2>/dev/null) || _gip=
        _gcc=$(json_get "$_gtmp" "$_gccf" 2>/dev/null | tr 'A-Z' 'a-z' | tr -cd 'a-z') || _gcc=
        _gasn=
        if [ -n "$_gasnf" ]; then
            _gasn=$(json_get "$_gtmp" "$_gasnf" 2>/dev/null) || _gasn=
            case $_gasn in [Aa][Ss][0-9]*) _gasn=${_gasn#*[Ss]} ;; esac
            _guard_geo_is_int "$_gasn" || _gasn=
        fi
        rm -f "$_gtmp"
        [ "${#_gcc}" -eq 2 ] || continue
        _gdir=$(dirname "$_ggl_cache"); mkdir -p "$_gdir"
        if _gt2=$(file_mktemp "$_gdir"); then
            {
                printf '{"ip":"%s","country":"%s"' "$(_guard_geo_json_string "$_gip")" "$(_guard_geo_json_string "$_gcc")"
                _guard_geo_is_int "$_gasn" && printf ',"asn":%s' "$_gasn"
                printf ',"provider":"%s","fetchedAt":%s,"ttlSeconds":%s}\n' "$(_guard_geo_json_string "$_gid")" "$(date +%s)" "$_gttl"
            } > "$_gt2"
            file_atomic_replace "$_ggl_cache" "$_gt2" || true; rm -f "$_gt2"
        fi
        _guard_geo_print "$_gip" "$_gcc" "$_gasn" "$_gid"; _ggl_ok=1; break
    done
    [ "$_ggl_ok" = 1 ] && return 0
    [ -f "$_ggl_cache" ] && { cli_warn "geo lookup failed; using last-known-good cache" 2>/dev/null || true; _guard_geo_emit_file "$_ggl_cache"; return $?; }
    printf '%s\n' "guard_geo: all providers failed" >&2; return 1
}

guard_geo_detect_direct() { guard_geo_lookup direct; }
guard_geo_detect_route() { [ -n "${1:-}" ] || { printf '%s\n' "guard_geo_detect_route: missing route" >&2; return 2; }; guard_geo_lookup route "$1"; }
