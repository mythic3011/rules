#!/bin/sh
# Load/validate runtime policy JSON and decide path verdicts.
# Prefix: guard_policy_
set -eu

_GUARD_POLICY_FILE=; _GUARD_NFT_FAMILY=inet; _GUARD_NFT_TABLE=openclash_guard
_GUARD_NFT_PREFIX=openclash-guard; _GUARD_POLICY_REVISION=
_GUARD_POLICY_STATE=disabled; _GUARD_POLICY_ENFORCEMENT=reject
_GUARD_POLICY_STATE_REASON=; _GUARD_POLICY_DEGRADED_COMPONENTS=

_guard_policy_default_path() { printf '%s\n' "${GUARD_POLICY_FILE:-/etc/openclash-guard/openclash-guard.json}"; }

_guard_policy_class_field() {
    _gpc_c=$(json_get "$_GUARD_POLICY_FILE" "services.${1}.protectionClass") || return 1
    json_get "$_GUARD_POLICY_FILE" "protectionClasses.${_gpc_c}.${2}"
}

guard_policy_validate_file() {
    _gpv_f=${1:-}
    [ -n "$_gpv_f" ] && [ -f "$_gpv_f" ] || { printf '%s\n' "guard_policy: missing policy file: ${_gpv_f:-}" >&2; return 1; }
    json_load "$_gpv_f" || { printf '%s\n' "guard_policy: invalid JSON: $_gpv_f" >&2; return 1; }
    printf '%s\n' "$_JSON_FLAT_DATA" | LC_ALL=C awk -F '\t' '
        {
            if ($0 == "" || $1 == "") next
            k = $1; v = $0; sub(/^[^\t]*\t/, "", v)
            if (k == "schemaVersion" && !gv++) ver = v
            else if (k == "nft.family" && !gf++) fam = v
            else if (k == "nft.table" && !gt++) tbl = v
            else if (k == "nft.commentPrefix" && !gp++) pfx = v
            else if (k == "protectionClasses" || index(k, "protectionClasses.") == 1) {
                has_cls = 1
                if (index(k, "protectionClasses.") == 1) {
                    np = split(substr(k, 19), p, "."); cls = p[1]
                    if (cls != "") {
                        if (!(cls in cs)) { cs[cls] = 1; clist[++nc] = cls }
                        if (np == 2 && !((cls, p[2]) in ch)) { ch[cls, p[2]] = 1; cv[cls, p[2]] = v }
                    }
                }
            } else if (k == "services" || index(k, "services.") == 1) {
                has_svc = 1
                if (index(k, "services.") == 1) {
                    np = split(substr(k, 10), p, "."); svc = p[1]
                    if (svc != "") {
                        if (!(svc in ss)) { ss[svc] = 1; slist[++ns] = svc }
                        if (np == 2 && p[2] == "protectionClass" && !(svc in scs)) { scs[svc] = 1; sc[svc] = v }
                    }
                }
            } else if (k == "gaming" || index(k, "gaming.") == 1) {
                has_game = 1
                if (k ~ /^gaming\.(udpPorts|udpSourcePorts|udpDestinationPorts|tcpPorts|protectedUdpPorts|destinationCidrs)(\.|$)/) {
                    d = split(k, p, ".")
                    if (d == 2 && v == "[]") next
                    if (d != 3 || p[3] !~ /^[0-9]+$/) { gbad = 1; next }
                    if (p[2] != "destinationCidrs") {
                        if (v !~ /^[0-9]+$/ || length(v) > 5 || v + 0 < 1 || v + 0 > 65535) gbad = 1
                        next
                    }
                    c = split(v, cidr, "/")
                    if (c > 2 || (c == 2 && (cidr[2] !~ /^[0-9]+$/ || length(cidr[2]) > 2 || cidr[2] + 0 > 32))) gbad = 1
                    if (split(cidr[1], o, ".") != 4) gbad = 1
                    for (i = 1; i <= 4; i++) if (o[i] !~ /^[0-9]+$/ || length(o[i]) > 3 || o[i] + 0 > 255) gbad = 1
                }
            }
        }
        END {
            if (ver != "1") { print "guard_policy: unsupported schemaVersion: " (ver != "" ? ver : "missing") > "/dev/stderr"; exit 1 }
            if (fam == "" || tbl == "" || pfx == "") { print "guard_policy: missing nft config" > "/dev/stderr"; exit 1 }
            if (fam !~ /^(inet|ip|ip6)$/) { print "guard_policy: invalid nft.family" > "/dev/stderr"; exit 1 }
            if (tbl !~ /^[A-Za-z][A-Za-z0-9_]*$/) { print "guard_policy: invalid nft.table" > "/dev/stderr"; exit 1 }
            if (pfx !~ /^[a-z][a-z0-9-]*$/) { print "guard_policy: invalid nft.commentPrefix" > "/dev/stderr"; exit 1 }
            if (!has_cls || !has_svc || !has_game) { print "guard_policy: missing required top-level section" > "/dev/stderr"; exit 1 }
            for (i = 1; i <= nc; i++) {
                cls = clist[i]; da = cv[cls, "directAllowed"]
                dr = ((cls, "directRequiresSupportedRegion") in cv) ? cv[cls, "directRequiresSupportedRegion"] : "false"
                fm = cv[cls, "failMode"]; qc = cv[cls, "quic"]; ks = cv[cls, "firewallKillSwitch"]
                if ((da != "true" && da != "false") || (dr != "true" && dr != "false") || \
                    (fm != "reject" && fm != "allow") || (qc != "proxy-or-reject" && qc != "reject" && qc != "allow") || \
                    (ks != "true" && ks != "false")) {
                    print "guard_policy: invalid protectionClass " cls > "/dev/stderr"; exit 1
                }
            }
            for (i = 1; i <= ns; i++) {
                svc = slist[i]; cls = sc[svc]
                if (cls == "" || !(cls in cs)) { print "guard_policy: invalid service class on " svc > "/dev/stderr"; exit 1 }
            }
            if (gbad) { print "guard_policy: invalid gaming list" > "/dev/stderr"; exit 1 }
        }
    '
}

guard_policy_load() {
    _gpl_p=${1:-$(_guard_policy_default_path)}
    guard_policy_validate_file "$_gpl_p" || return $?
    _GUARD_POLICY_FILE=$_gpl_p
    _gpl_v=$(printf '%s\n' "$_JSON_FLAT_DATA" | LC_ALL=C awk -F '\t' '
        {
            if ($0 == "" || $1 == "") next
            v = $0; sub(/^[^\t]*\t/, "", v)
            if ($1 == "nft.family" && !gf++) fam = v
            else if ($1 == "nft.table" && !gt++) tbl = v
            else if ($1 == "nft.commentPrefix" && !gp++) pfx = v
            else if ($1 == "revision" && !gr++) rev = v
        }
        END { printf "=%s\n=%s\n=%s\n=%s\n", fam, tbl, pfx, rev }
    ')
    { IFS= read -r _GUARD_NFT_FAMILY; IFS= read -r _GUARD_NFT_TABLE; IFS= read -r _GUARD_NFT_PREFIX; IFS= read -r _GUARD_POLICY_REVISION; } <<EOF
$_gpl_v
EOF
    _GUARD_NFT_FAMILY=${_GUARD_NFT_FAMILY#=}; _GUARD_NFT_TABLE=${_GUARD_NFT_TABLE#=}
    _GUARD_NFT_PREFIX=${_GUARD_NFT_PREFIX#=}; _GUARD_POLICY_REVISION=${_GUARD_POLICY_REVISION#=}
}

guard_firewall_table_state() {
    command -v nft >/dev/null 2>&1 || { printf 'unavailable\n'; return 0; }
    nft_table_exists "${_GUARD_NFT_FAMILY:-inet}" "${_GUARD_NFT_TABLE:-openclash_guard}" && printf 'active\n' || printf 'absent\n'
}

guard_policy_needs_failclosed() {
    [ -n "${_GUARD_POLICY_FILE:-}" ] && json_load "$_GUARD_POLICY_FILE" >/dev/null 2>&1 || return 1
    printf '%s\n' "$_JSON_FLAT_DATA" | LC_ALL=C awk -F '\t' '
        index($1, "services.") == 1 {
            np = split(substr($1, 10), p, "."); s = p[1]
            if (s != "" && np == 2 && p[2] == "protectionClass" && !(s in sc)) {
                v = $0; sub(/^[^\t]*\t/, "", v); sc[s] = v; sl[++ns] = s
            }
        }
        index($1, "protectionClasses.") == 1 {
            np = split(substr($1, 19), p, "."); c = p[1]; f = p[2]
            if (c != "" && np == 2 && (f == "firewallKillSwitch" || f == "directAllowed") && !((c, f) in cs)) {
                v = $0; sub(/^[^\t]*\t/, "", v); cs[c, f] = 1; cv[c, f] = v
            }
        }
        END {
            for (i = 1; i <= ns; i++) {
                c = sc[sl[i]]
                ks = ((c, "firewallKillSwitch") in cv) ? cv[c, "firewallKillSwitch"] : "false"
                da = ((c, "directAllowed") in cv) ? cv[c, "directAllowed"] : "true"
                if (ks == "true" || da == "false") exit 0
            }
            exit 1
        }
    '
}

_guard_policy_mark_degraded() {
    _GUARD_POLICY_STATE=degraded
    if [ -z "$_GUARD_POLICY_STATE_REASON" ]; then _GUARD_POLICY_STATE_REASON=$1
    elif [ "$_GUARD_POLICY_STATE_REASON" != "$1" ]; then _GUARD_POLICY_STATE_REASON=multiple-degraded-components; fi
    case " $_GUARD_POLICY_DEGRADED_COMPONENTS " in
        *" $2 "*) ;;
        *) _GUARD_POLICY_DEGRADED_COMPONENTS=${_GUARD_POLICY_DEGRADED_COMPONENTS:+${_GUARD_POLICY_DEGRADED_COMPONENTS} }${2} ;;
    esac
}

guard_policy_refresh_state() {
    _GUARD_POLICY_STATE=ok; _GUARD_POLICY_ENFORCEMENT=allow-proxy; _GUARD_POLICY_STATE_REASON=; _GUARD_POLICY_DEGRADED_COMPONENTS=
    [ "${_GUARD_UCI_ENABLED:-1}" = 0 ] && { _GUARD_POLICY_STATE=disabled; _GUARD_POLICY_ENFORCEMENT=disabled; _GUARD_POLICY_STATE_REASON=guard-disabled; return 0; }
    _gps_fc=0
    guard_policy_needs_failclosed && _gps_fc=1 || true
    [ "$_gps_fc" = 1 ] && [ "$_GUARD_DNS_DOMAIN_SET" = unavailable ] && {
        _GUARD_POLICY_ENFORCEMENT=reject; _guard_policy_mark_degraded domain-set-backend-unavailable dns.domainSetBackend
    }
    if [ "$_GUARD_OC_HEALTHY" != 1 ] && { [ "${_GUARD_UCI_KILL_SWITCH:-1}" = 1 ] || [ "$_gps_fc" = 1 ]; }; then
        _GUARD_POLICY_ENFORCEMENT=reject; _guard_policy_mark_degraded openclash-unhealthy openclash.healthy
    fi
}

guard_policy_port_in_list() {
    _gpi_l=$(json_list "$_GUARD_POLICY_FILE" "$2" 2>/dev/null) || return 1
    for _gpi_i in $_gpi_l; do [ "$_gpi_i" = "$1" ] && return 0; done; return 1
}

guard_policy_region_allowed() {
    [ -n "${2:-}" ] || return 1
    _gpra_l=$(json_list "$_GUARD_POLICY_FILE" "services.${1}.allowedRegions" 2>/dev/null) || return 1
    for _gpra_i in $_gpra_l; do [ "$_gpra_i" = "$2" ] && return 0; done; return 1
}

guard_policy_eval() {
    _gpe_s=${1:-}; _gpe_pr=${2:-}; _gpe_dp=${3:-}; _gpe_sr=${4:-}; _gpe_ds=${5:-}; _gpe_sp=${6:-}; _gpe_g=0
    if [ -n "$_gpe_dp" ] && guard_policy_port_in_list "$_gpe_dp" gaming.protectedUdpPorts; then _gpe_g=0
    elif guard_game_flow_eligible "$_gpe_pr" "$_gpe_sp" "$_gpe_dp" "$_gpe_sr" "$_gpe_ds"; then _gpe_g=1; fi
    if [ "$_GUARD_POLICY_ENFORCEMENT" = reject ] || [ "$_GUARD_OC_HEALTHY" != 1 ]; then
        [ -n "$_gpe_s" ] || { printf 'reject\n'; return 0; }
        _gpe_ks=$(_guard_policy_class_field "$_gpe_s" firewallKillSwitch 2>/dev/null) || _gpe_ks=false
        { [ "$_gpe_ks" = true ] || [ "${_GUARD_UCI_KILL_SWITCH:-1}" = 1 ]; } && { printf 'reject\n'; return 0; }
    fi
    if [ -n "$_gpe_s" ]; then
        _gpe_da=$(_guard_policy_class_field "$_gpe_s" directAllowed) || _gpe_da=false
        _gpe_fm=$(_guard_policy_class_field "$_gpe_s" failMode) || _gpe_fm=reject
        _gpe_px=0; [ "$_GUARD_PROXY_HEALTHY" = 1 ] && guard_policy_region_allowed "$_gpe_s" "$_GUARD_PROXY_REGION" && _gpe_px=1
        if [ "$_gpe_da" = false ]; then
            [ "$_gpe_px" = 1 ] && printf 'reject-direct\n' || printf 'reject\n'; return 0
        fi
        _gpe_dr=$(_guard_policy_class_field "$_gpe_s" directRequiresSupportedRegion 2>/dev/null) || _gpe_dr=false
        if [ "$_gpe_dr" = true ]; then
            guard_policy_region_allowed "$_gpe_s" "$_GUARD_NET_DIRECT_REGION" && { printf 'allow-direct\n'; return 0; }
            [ "$_gpe_px" = 1 ] && printf 'allow-proxy\n' || printf 'reject\n'; return 0
        fi
        [ "$_gpe_g" = 1 ] && { printf 'allow-direct\n'; return 0; }
        [ "$_gpe_px" = 1 ] && { printf 'allow-proxy\n'; return 0; }
        printf '%s\n' "$_gpe_fm"; return 0
    fi
    [ "$_gpe_g" = 1 ] && printf 'allow-direct\n' || printf 'allow-proxy\n'
}

guard_policy_json_extra() {
    printf '"state":"%s","enforcement":"%s","policyRevision":"%s","stateReason":"%s","degradedComponents":[' \
        "$(_guard_env_json_string "$_GUARD_POLICY_STATE")" "$(_guard_env_json_string "$_GUARD_POLICY_ENFORCEMENT")" \
        "$(_guard_env_json_string "$_GUARD_POLICY_REVISION")" "$(_guard_env_json_string "$_GUARD_POLICY_STATE_REASON")"
    _gpje_f=1
    for _gpje_c in $_GUARD_POLICY_DEGRADED_COMPONENTS; do
        [ "$_gpje_f" = 1 ] && _gpje_f=0 || printf ','
        printf '"%s"' "$(_guard_env_json_string "$_gpje_c")"
    done
    printf ']'
}
