#!/bin/sh
# Read-only health probes for OpenClash Guard runtime state.
# Prefix: guard_health_
set -eu

_GUARD_HEALTH_DP_EXPECTED=0; _GUARD_HEALTH_DP_STATE=inactive
_GUARD_HEALTH_DP_SOURCE_RULE=not-required; _GUARD_HEALTH_DP_DESTINATION_RULE=not-required
_GUARD_HEALTH_DP_REASON=

_guard_health_dataplane_reset() {
    _GUARD_HEALTH_DP_EXPECTED=0; _GUARD_HEALTH_DP_STATE=inactive
    _GUARD_HEALTH_DP_SOURCE_RULE=not-required; _GUARD_HEALTH_DP_DESTINATION_RULE=not-required; _GUARD_HEALTH_DP_REASON=
}

_guard_health_dataplane_fail() { _GUARD_HEALTH_DP_STATE=failed; _GUARD_HEALTH_DP_REASON=$1; return 1; }

guard_health_dataplane_probe() {
    _ghp_ns=${1:-0}; _ghp_nd=${2:-0}; _ghp_ndst=${3:-0}
    _GUARD_HEALTH_DP_STATE=failed; _GUARD_HEALTH_DP_REASON=
    _GUARD_HEALTH_DP_SOURCE_RULE=not-required; _GUARD_HEALTH_DP_DESTINATION_RULE=not-required
    command -v nft >/dev/null 2>&1 || { _guard_health_dataplane_fail nft-unavailable; return $?; }
    _ghp_list=$(nft_list_chain "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" 2>/dev/null) || {
        _guard_health_dataplane_fail target-chain-unavailable; return $?; }
    if printf '%s\n' "$_ghp_list" | grep -F "jump $_GUARD_DATAPLANE_CHAIN" >/dev/null 2>&1 || \
       nft_chain_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_CHAIN"; then
        _guard_health_dataplane_fail stale-legacy-dataplane; return $?
    fi
    _ghp_cap=$(guard_dataplane_capability_mark) || { _guard_health_dataplane_fail capability-mark-invalid; return $?; }
    _ghp_res=$(printf '%s\n' "$_ghp_list" | \
        _GH_ANC="${GUARD_OPENCLASH_UDP_ANCHOR:-jump openclash_upnp}" \
        _GH_CP="${_GUARD_DATAPLANE_COMMENT_PREFIX}" \
        _GH_SRC="ip saddr $(_guard_dataplane_src_set | sed 's/^/@/')" \
        _GH_PROT="udp dport != $(_guard_dataplane_protected_set | sed 's/^/@/')" \
        _GH_SP="udp sport $(_guard_dataplane_sport_set | sed 's/^/@/')" \
        _GH_DP="udp dport $(_guard_dataplane_dport_set | sed 's/^/@/')" \
        _GH_DST="ip daddr $(_guard_dataplane_dst_set | sed 's/^/@/')" \
        _GH_CAP="meta mark set $_ghp_cap" \
        _GH_NS="$_ghp_ns" _GH_ND="$_ghp_nd" _GH_NDST="$_ghp_ndst" \
        awk '
            function chk(req, cnt, line, anc, need_dst) {
                if (req != "1") return (cnt != 0 ? "unexpected" : "not-required")
                if (cnt == 0) return "missing"
                if (cnt != 1) return "duplicate"
                if (line == "") return "malformed"
                if (line >= anc) return "misordered"
                return "present"
            }
            BEGIN {
                anc=ENVIRON["_GH_ANC"]; cp=ENVIRON["_GH_CP"]; src=ENVIRON["_GH_SRC"]; prot=ENVIRON["_GH_PROT"]
                sp=ENVIRON["_GH_SP"]; dp=ENVIRON["_GH_DP"]; dst=ENVIRON["_GH_DST"]; cap=ENVIRON["_GH_CAP"]
                ns=ENVIRON["_GH_NS"]; nd=ENVIRON["_GH_ND"]; ndst=ENVIRON["_GH_NDST"]
                msrc=cp ":source"; mdst=cp ":destination"
            }
            {
                if (($0 ~ /ip protocol udp/ || $0 ~ /meta l4proto udp/) && $0 !~ /saddr|daddr|sport|dport|iifname|oifname/) {
                    if (a1 == "" && index($0, anc)) a1 = NR
                    if (a2 == "" && /meta l4proto udp/ && /meta mark set/) a2 = NR
                }
                hasdst = index($0, dst) > 0
                dmatch = (ndst == "1" ? hasdst : !hasdst)
                ret = ($0 ~ /(^|[[:space:]])return([[:space:]]|$)/)
                if (index($0, "comment \"" msrc "\"")) {
                    sc++
                    if (sl == "" && ret && dmatch && index($0, src) && index($0, prot) && index($0, sp) && index($0, cap)) sl = NR
                }
                if (index($0, "comment \"" mdst "\"")) {
                    dc++
                    if (dl == "" && ret && dmatch && index($0, src) && index($0, prot) && index($0, dp) && index($0, cap)) dl = NR
                }
            }
            END {
                a = (a1 != "" ? a1 : a2)
                if (a == "") { print "NOANC\tnot-required\tnot-required"; exit }
                print "OK\t" chk(ns, sc+0, sl, a, ndst) "\t" chk(nd, dc+0, dl, a, ndst)
            }
        ')
    _ghp_tab=$(printf '\t')
    IFS="$_ghp_tab" read -r _ghp_tag _GUARD_HEALTH_DP_SOURCE_RULE _GUARD_HEALTH_DP_DESTINATION_RULE <<EOF
$_ghp_res
EOF
    [ "$_ghp_tag" = "OK" ] || { _guard_health_dataplane_fail generic-udp-anchor-unavailable; return $?; }
    if { [ "$_GUARD_HEALTH_DP_SOURCE_RULE" != present ] && [ "$_GUARD_HEALTH_DP_SOURCE_RULE" != not-required ]; }; then
        _guard_health_dataplane_fail "source-rule-$_GUARD_HEALTH_DP_SOURCE_RULE"; return $?
    fi
    if { [ "$_GUARD_HEALTH_DP_DESTINATION_RULE" != present ] && [ "$_GUARD_HEALTH_DP_DESTINATION_RULE" != not-required ]; }; then
        _guard_health_dataplane_fail "destination-rule-$_GUARD_HEALTH_DP_DESTINATION_RULE"; return $?
    fi
    _GUARD_HEALTH_DP_STATE=ready; return 0
}

guard_health_dataplane_assess() {
    _guard_health_dataplane_reset
    if command -v guard_ctx_ensure_env >/dev/null 2>&1; then guard_ctx_ensure_uci; guard_ctx_ensure_env
    else command -v guard_game_read_uci >/dev/null 2>&1 && guard_game_read_uci; guard_env_detect; fi
    [ "$_GUARD_GAME_ENABLED" = 1 ] || { _GUARD_HEALTH_DP_REASON=gaming-bypass-disabled; return 0; }
    [ "${_GUARD_OC_HEALTHY:-0}" = 1 ] || { _GUARD_HEALTH_DP_REASON=openclash-unhealthy; return 0; }
    guard_policy_load "$(_guard_policy_default_path)" >/dev/null 2>&1 || { _GUARD_HEALTH_DP_REASON=runtime-policy-unavailable; return 0; }
    [ -n "$(guard_game_src_ips)" ] || { _GUARD_HEALTH_DP_REASON=no-trusted-gaming-clients; return 0; }
    _gha_sp=$(guard_game_udp_source_ports); _gha_dp=$(guard_game_safe_udp_destination_ports)
    [ -n "$_gha_sp" ] || [ -n "$_gha_dp" ] || { _GUARD_HEALTH_DP_REASON=no-directional-gaming-ports; return 0; }
    [ -n "$(guard_game_protected_udp_ports)" ] || { _GUARD_HEALTH_DP_REASON=protected-udp-metadata-unavailable; return 0; }
    _gha_cidrs=$(json_list "$_GUARD_POLICY_FILE" gaming.destinationCidrs 2>/dev/null) || _gha_cidrs=
    _GUARD_HEALTH_DP_EXPECTED=1
    guard_health_dataplane_probe "$([ -n "$_gha_sp" ] && printf 1 || printf 0)" \
        "$([ -n "$_gha_dp" ] && printf 1 || printf 0)" "$([ -n "$_gha_cidrs" ] && printf 1 || printf 0)"
}

guard_health_check_run() {
    _ghc_json=${_GUARD_JSON:-0}
    while [ "$#" -gt 0 ]; do
        case $1 in --json) _ghc_json=1; shift ;; *) cli_error "unknown health-check option: $1"; return 2 ;; esac
    done
    _ghc_valid=1; _ghc_reason=
    guard_install_validate || { _ghc_valid=0; _ghc_reason=$_GUARD_SETUP_INVALID_REASON; }
    _ghc_svc=$(_guard_install_service_state 2>/dev/null) || true; : "${_ghc_svc:=missing}"
    if [ "$_ghc_svc" = missing ] || [ "$_ghc_svc" = disabled ]; then
        _ghc_valid=0; : "${_ghc_reason:=Guard service is $_ghc_svc}"
    fi
    _ghc_ov=$(guard_overlay_activation)
    guard_health_dataplane_assess || { _ghc_valid=0; : "${_ghc_reason:=gaming DIRECT dataplane: $_GUARD_HEALTH_DP_REASON}"; }
    guard_health_tunnel_assess || { _ghc_valid=0; : "${_ghc_reason:=classified tunnel egress: $_GUARD_HEALTH_TUN_REASON}"; }
    if [ "$_ghc_json" = 1 ]; then
        [ "$_ghc_valid" = 1 ] && _bhv=true || _bhv=false
        [ -x "$(_guard_install_hotplug)" ] && [ -x "$(_guard_install_fw4)" ] && _bhf=true || _bhf=false
        [ "$_GUARD_HEALTH_DP_EXPECTED" = 1 ] && _bhde=true || _bhde=false
        [ "$_GUARD_HEALTH_TUN_EXPECTED" = 1 ] && _bhte=true || _bhte=false
        printf '{"healthy":%s,"service":"%s","firewallHooks":%s,"rules":{"activation":"%s","data":"preserved"},"dataplane":{"expected":%s,"state":"%s","sourceRule":"%s","destinationRule":"%s","reason":"%s"},"tunnelEgress":{"expected":%s,"state":"%s","mark":"%s","interfaces":"%s","rules":"%s","reason":"%s"},"reason":"%s"}\n' \
            "$_bhv" "$(_guard_env_json_string "$_ghc_svc")" "$_bhf" "$(_guard_env_json_string "$_ghc_ov")" \
            "$_bhde" "$(_guard_env_json_string "$_GUARD_HEALTH_DP_STATE")" "$(_guard_env_json_string "$_GUARD_HEALTH_DP_SOURCE_RULE")" \
            "$(_guard_env_json_string "$_GUARD_HEALTH_DP_DESTINATION_RULE")" "$(_guard_env_json_string "$_GUARD_HEALTH_DP_REASON")" \
            "$_bhte" "$(_guard_env_json_string "$_GUARD_HEALTH_TUN_STATE")" "$(_guard_env_json_string "$_GUARD_HEALTH_TUN_MARK")" \
            "$(_guard_env_json_string "$_GUARD_HEALTH_TUN_IFACES")" "$(_guard_env_json_string "$_GUARD_HEALTH_TUN_RULES")" \
            "$(_guard_env_json_string "$_GUARD_HEALTH_TUN_REASON")" "$(_guard_env_json_string "$_ghc_reason")"
    else
        cli_section "OpenClash Guard health check"
        cli_kv install "$([ "$_ghc_valid" = 1 ] && printf healthy || printf unhealthy)"
        cli_kv service "$_ghc_svc"
        cli_kv firewall.hotplug "$([ -x "$(_guard_install_hotplug)" ] && printf present || printf missing)"
        cli_kv firewall.fw4 "$([ -x "$(_guard_install_fw4)" ] && printf present || printf missing)"
        cli_kv rules.activation "$_ghc_ov"
        cli_kv gaming.dataplane.expected "$_GUARD_HEALTH_DP_EXPECTED"; cli_kv gaming.dataplane.state "$_GUARD_HEALTH_DP_STATE"
        cli_kv gaming.dataplane.sourceRule "$_GUARD_HEALTH_DP_SOURCE_RULE"; cli_kv gaming.dataplane.destinationRule "$_GUARD_HEALTH_DP_DESTINATION_RULE"
        [ -z "$_GUARD_HEALTH_DP_REASON" ] || cli_kv gaming.dataplane.reason "$_GUARD_HEALTH_DP_REASON"
        cli_kv tunnel.egress.expected "$_GUARD_HEALTH_TUN_EXPECTED"; cli_kv tunnel.egress.state "$_GUARD_HEALTH_TUN_STATE"
        [ -z "$_GUARD_HEALTH_TUN_MARK" ] || cli_kv tunnel.egress.mark "$_GUARD_HEALTH_TUN_MARK"
        [ -z "$_GUARD_HEALTH_TUN_IFACES" ] || cli_kv tunnel.egress.interfaces "$_GUARD_HEALTH_TUN_IFACES"
        cli_kv tunnel.egress.rules "$_GUARD_HEALTH_TUN_RULES"
        [ -z "$_GUARD_HEALTH_TUN_REASON" ] || cli_kv tunnel.egress.reason "$_GUARD_HEALTH_TUN_REASON"
        [ -z "$_ghc_reason" ] || cli_kv reason "$_ghc_reason"
    fi
    [ "$_ghc_valid" = 1 ]
}
