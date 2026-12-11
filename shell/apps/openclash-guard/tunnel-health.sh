#!/bin/sh
# Read-only health probe for Guard-owned OpenClash classified tunnel egress.
# Prefix: guard_health_tunnel_
set -eu

_GUARD_HEALTH_TUN_EXPECTED=0; _GUARD_HEALTH_TUN_STATE=inactive; _GUARD_HEALTH_TUN_MARK=
_GUARD_HEALTH_TUN_IFACES=; _GUARD_HEALTH_TUN_RULES=not-required; _GUARD_HEALTH_TUN_REASON=

_guard_health_tunnel_reset() {
    _GUARD_HEALTH_TUN_EXPECTED=0; _GUARD_HEALTH_TUN_STATE=inactive; _GUARD_HEALTH_TUN_MARK=
    _GUARD_HEALTH_TUN_IFACES=; _GUARD_HEALTH_TUN_RULES=not-required; _GUARD_HEALTH_TUN_REASON=
}

_guard_health_tunnel_fail() { _GUARD_HEALTH_TUN_STATE=failed; _GUARD_HEALTH_TUN_REASON=$1; return 1; }

guard_health_tunnel_probe() {
    _ght_m=${1:-}; _ght_ifs=${2:-}
    _GUARD_HEALTH_TUN_STATE=failed; _GUARD_HEALTH_TUN_REASON=; _GUARD_HEALTH_TUN_RULES=missing
    [ -n "$_ght_m" ] || { _guard_health_tunnel_fail generic-mark-unavailable; return $?; }
    [ -n "$_ght_ifs" ] || { _guard_health_tunnel_fail openclash-tun-interface-unavailable; return $?; }
    command -v nft >/dev/null 2>&1 || { _guard_health_tunnel_fail nft-unavailable; return $?; }
    if command -v nft_list_chain >/dev/null 2>&1; then
        _ght_list=$(nft_list_chain "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" forward 2>/dev/null) || { _guard_health_tunnel_fail guard-forward-unavailable; return $?; }
    else
        _ght_list=$(nft -a list chain "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" forward 2>/dev/null) || { _guard_health_tunnel_fail guard-forward-unavailable; return $?; }
    fi
    _ght_res=$(printf '%s\n' "$_ght_list" | \
        _GHT_PFX="$_GUARD_NFT_PREFIX" _GHT_MARK="$_ght_m" _GHT_IFS="$_ght_ifs" awk '
            function nmark(r, h) {
                h = tolower(r); sub(/^0x/, "", h)
                if (h !~ /^[0-9a-f]+$/ || length(h) > 8) return ""
                sub(/^0+/, "", h); return "0x" (h == "" ? "0" : h)
            }
            BEGIN {
                pfx=ENVIRON["_GHT_PFX"]; wanted=nmark(ENVIRON["_GHT_MARK"])
                mp="comment \"" pfx ":protected-udp\""; mk="comment \"" pfx ":kill-switch\""; mt="comment \"" pfx ":tunnel-egress\""
                ni=split(ENVIRON["_GHT_IFS"], ifs, /[[:space:]]+/)
            }
            {
                if (index($0, mp)) { pc++; if (pl == "") pl = NR }
                if (index($0, mk)) { kc++; if (kl == "") kl = NR }
                if (index($0, mt)) {
                    tc++; acc = ($0 ~ /(^|[[:space:]])accept([[:space:]]|$)/); val = ""
                    if (match($0, /meta mark 0x[0-9A-Fa-f]+/)) { val = nmark(substr($0, RSTART + 10, RLENGTH - 10)) }
                    for (i = 1; i <= ni; i++) if (ifs[i] != "" && index($0, "oifname \"" ifs[i] "\"")) {
                        ic[i]++
                        if (il[i] == "" && acc && wanted != "" && val == wanted) il[i] = NR
                    }
                }
            }
            END {
                if ((pc + 0) != 1) { print "malformed\tprotected-udp-anchor-invalid"; exit }
                if ((kc + 0) != 1) { print "malformed\tkill-switch-anchor-invalid"; exit }
                if (pl >= kl) { print "misordered\tguard-anchor-order-invalid"; exit }
                exp_n = 0
                for (i = 1; i <= ni; i++) {
                    if (ifs[i] == "") continue; exp_n++
                    if ((ic[i] + 0) == 0) { print "missing\tmissing-interface-" ifs[i]; exit }
                    if ((ic[i] + 0) != 1) { print "duplicate\tduplicate-interface-" ifs[i]; exit }
                    if (il[i] == "") { print "malformed\tmalformed-interface-" ifs[i]; exit }
                    if (il[i] <= pl || il[i] >= kl) { print "misordered\tmisordered-interface-" ifs[i]; exit }
                }
                if ((tc + 0) != exp_n) { print "unexpected\tunexpected-tunnel-egress-rule"; exit }
                print "present\t"
            }
        ')
    _ght_tab=$(printf '\t')
    IFS="$_ght_tab" read -r _GUARD_HEALTH_TUN_RULES _GUARD_HEALTH_TUN_REASON <<EOF
$_ght_res
EOF
    [ "$_GUARD_HEALTH_TUN_RULES" = present ] || { _GUARD_HEALTH_TUN_STATE=failed; return 1; }
    _GUARD_HEALTH_TUN_STATE=ready; return 0
}

guard_health_tunnel_assess() {
    _guard_health_tunnel_reset
    if command -v guard_ctx_ensure_env >/dev/null 2>&1; then guard_ctx_ensure_uci; guard_ctx_ensure_env
    else command -v guard_kill_read_uci >/dev/null 2>&1 && guard_kill_read_uci; guard_env_detect; fi
    [ "${_GUARD_OC_HEALTHY:-0}" = 1 ] || { _GUARD_HEALTH_TUN_REASON=openclash-unhealthy; return 0; }
    guard_policy_load "$(_guard_policy_default_path)" >/dev/null 2>&1 || { _GUARD_HEALTH_TUN_REASON=runtime-policy-unavailable; return 0; }
    guard_policy_refresh_state
    [ "${_GUARD_POLICY_ENFORCEMENT:-}" = reject ] || { _GUARD_HEALTH_TUN_REASON=fail-closed-policy-inactive; return 0; }
    [ "${_GUARD_NFT_AVAILABLE:-0}" = 1 ] || { _GUARD_HEALTH_TUN_REASON=nft-unavailable; return 0; }
    _ghta_m=$(_guard_kill_openclash_tunnel_mark 2>/dev/null) || _ghta_m=
    [ -n "$_ghta_m" ] || { _GUARD_HEALTH_TUN_REASON=generic-mark-unavailable; return 0; }
    _ghta_ifs=$(_guard_kill_openclash_tunnel_ifaces 2>/dev/null) || _ghta_ifs=
    [ -n "$_ghta_ifs" ] || { _GUARD_HEALTH_TUN_REASON=openclash-tun-interface-unavailable; return 0; }
    _GUARD_HEALTH_TUN_EXPECTED=1; _GUARD_HEALTH_TUN_MARK=$_ghta_m; _GUARD_HEALTH_TUN_IFACES=$_ghta_ifs
    guard_health_tunnel_probe "$_ghta_m" "$_ghta_ifs"
}
