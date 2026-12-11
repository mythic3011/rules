#!/bin/sh
# Guard-owned OpenClash gaming dataplane reconciliation.
# Prefix: guard_dataplane_
set -eu

_GUARD_DATAPLANE_FAMILY=${GUARD_OPENCLASH_NFT_FAMILY:-inet}
_GUARD_DATAPLANE_TABLE=${GUARD_OPENCLASH_NFT_TABLE:-fw4}
_GUARD_DATAPLANE_TARGET_CHAIN=${GUARD_OPENCLASH_MANGLE_CHAIN:-openclash_mangle}
_GUARD_DATAPLANE_CHAIN=${GUARD_DATAPLANE_CHAIN:-openclash_guard_gaming_direct}
_GUARD_DATAPLANE_SET_PREFIX=${GUARD_DATAPLANE_SET_PREFIX:-openclash_guard_gaming_}
_GUARD_DATAPLANE_COMMENT_PREFIX=${GUARD_DATAPLANE_COMMENT_PREFIX:-openclash-guard:gaming-direct}
_GUARD_DATAPLANE_CAPABILITY_MARK=${GUARD_DATAPLANE_CAPABILITY_MARK:-0x40000000}
_GUARD_DATAPLANE_READY=0; _GUARD_DATAPLANE_TABLE_EXISTS=0; _GUARD_DATAPLANE_TARGET_EXISTS=0; _GUARD_DATAPLANE_CHAIN_EXISTS=0
_GUARD_DATAPLANE_SRC_SET_EXISTS=0; _GUARD_DATAPLANE_SPORT_SET_EXISTS=0; _GUARD_DATAPLANE_DPORT_SET_EXISTS=0
_GUARD_DATAPLANE_DST_SET_EXISTS=0; _GUARD_DATAPLANE_PROTECTED_SET_EXISTS=0
_GUARD_DATAPLANE_TARGET_HANDLE=; _GUARD_DATAPLANE_OLD_JUMP_HANDLES=; _GUARD_DATAPLANE_DIRECT_IFACE=
_GUARD_DATAPLANE_SRCS=; _GUARD_DATAPLANE_SOURCE_PORTS=; _GUARD_DATAPLANE_DESTINATION_PORTS=
_GUARD_DATAPLANE_DESTINATION_CIDRS=; _GUARD_DATAPLANE_PROTECTED_PORTS=

_guard_dataplane_validate_env() {
    case ${_GUARD_DATAPLANE_FAMILY:-} in inet|ip|ip6) ;; *) printf '%s\n' "guard_dataplane: invalid nft family: ${_GUARD_DATAPLANE_FAMILY:-}" >&2; return 2 ;; esac
    case ${_GUARD_DATAPLANE_TABLE:-} in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) printf '%s\n' "guard_dataplane: invalid nft table: ${_GUARD_DATAPLANE_TABLE:-}" >&2; return 2 ;; esac
    case ${_GUARD_DATAPLANE_TARGET_CHAIN:-} in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) printf '%s\n' "guard_dataplane: invalid mangle chain: ${_GUARD_DATAPLANE_TARGET_CHAIN:-}" >&2; return 2 ;; esac
    case ${_GUARD_DATAPLANE_CHAIN:-} in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) printf '%s\n' "guard_dataplane: invalid dataplane chain: ${_GUARD_DATAPLANE_CHAIN:-}" >&2; return 2 ;; esac
    case ${_GUARD_DATAPLANE_SET_PREFIX:-} in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) printf '%s\n' "guard_dataplane: invalid set prefix: ${_GUARD_DATAPLANE_SET_PREFIX:-}" >&2; return 2 ;; esac
    case ${_GUARD_DATAPLANE_COMMENT_PREFIX:-} in ''|*[!A-Za-z0-9_.:-]*) printf '%s\n' "guard_dataplane: invalid comment prefix: ${_GUARD_DATAPLANE_COMMENT_PREFIX:-}" >&2; return 2 ;; esac
}

guard_dataplane_capability_mark() {
    case $_GUARD_DATAPLANE_CAPABILITY_MARK in
        0x[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]) [ "$_GUARD_DATAPLANE_CAPABILITY_MARK" != 0x00000000 ] || return 1 ;;
        *) return 1 ;;
    esac
    printf '%s\n' "$_GUARD_DATAPLANE_CAPABILITY_MARK"
}

_guard_dp_uci_get() {
    if command -v uci_get_var >/dev/null 2>&1; then uci_get_var _gdpv "$1" "" 2>/dev/null || _gdpv=; printf '%s\n' "$_gdpv"
    elif command -v uci_get_default >/dev/null 2>&1; then uci_get_default "$1" "" 2>/dev/null || true
    elif command -v uci >/dev/null 2>&1; then uci -q get "$1" 2>/dev/null || true; fi
}

guard_dataplane_resolve_direct_iface() {
    _gd_if=${GUARD_DIRECT_WAN_IFACE:-}
    [ -n "$_gd_if" ] || _gd_if=$(_guard_dp_uci_get openclash_guard.udp.direct_iface)
    if [ -z "$_gd_if" ] && command -v ubus >/dev/null 2>&1 && command -v jsonfilter >/dev/null 2>&1; then
        _gd_st=$(ubus call network.interface.wan status 2>/dev/null) || _gd_st=
        [ -n "$_gd_st" ] && _gd_if=$(jsonfilter -s "$_gd_st" -e '@.l3_device' 2>/dev/null) || _gd_if=
    fi
    if [ -z "$_gd_if" ]; then
        _gd_if=$(_guard_dp_uci_get network.wan.device)
        if [ -z "$_gd_if" ]; then _gd_if=$(_guard_dp_uci_get network.wan.ifname); set -- $_gd_if; _gd_if=${1:-}; fi
    fi
    if [ -z "$_gd_if" ] && command -v ip >/dev/null 2>&1; then
        _gd_if=$(ip -4 route show default 2>/dev/null | awk '$1=="default"{for(i=1;i<=NF;i++)if($i=="dev"&&i+1<=NF){print $(i+1);exit}}') || _gd_if=
    fi
    case ${_gd_if:-} in ''|*[!A-Za-z0-9_.:@-]*) return 1 ;; esac
    ! command -v ip >/dev/null 2>&1 || ip link show dev "$_gd_if" >/dev/null 2>&1 || return 1
    printf '%s\n' "$_gd_if"
}

guard_dataplane_find_target_handle() {
    _guard_dataplane_validate_env || return $?
    _gd_list=$(nft_list_chain "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" 2>/dev/null) || return 1
    _gd_h=$(printf '%s\n' "$_gd_list" | _GUARD_DP_ANCHOR="${GUARD_OPENCLASH_UDP_ANCHOR:-jump openclash_upnp}" awk '
        BEGIN { anchor = ENVIRON["_GUARD_DP_ANCHOR"] }
        ($0 ~ /ip protocol udp/ || $0 ~ /meta l4proto udp/) && $0 !~ /saddr|daddr|sport|dport|iifname|oifname/ {
            if (match($0, /# handle [0-9]+/)) {
                v = substr($0, RSTART + 9); gsub(/[^0-9].*/, "", v)
                if (v != "") {
                    if (h1 == "" && index($0, anchor)) h1 = v
                    if (h2 == "" && /meta l4proto udp/ && /meta mark set/) h2 = v
                }
            }
        }
        END { print (h1 != "" ? h1 : h2) }
    ')
    [ -n "$_gd_h" ] || return 1
    printf '%s\n' "$_gd_h"
}

_guard_dataplane_capture_owned_state() {
    [ "$_GUARD_DATAPLANE_TABLE_EXISTS" = 1 ] || return 0
    _gd_p=$_GUARD_DATAPLANE_SET_PREFIX
    if _gd_l=$(nft_list_table "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" 2>/dev/null) && [ -n "$_gd_l" ]; then
        _gd_sum=$(printf '%s\n' "$_gd_l" | \
            _GD_TC="$_GUARD_DATAPLANE_TARGET_CHAIN" _GD_GC="$_GUARD_DATAPLANE_CHAIN" \
            _GD_SP="$_gd_p" _GD_CP="$_GUARD_DATAPLANE_COMMENT_PREFIX" awk '
                BEGIN {
                    tc=ENVIRON["_GD_TC"]; gc=ENVIRON["_GD_GC"]; sp=ENVIRON["_GD_SP"]; cp=ENVIRON["_GD_CP"]
                    te=0; ce=0; se=0; spe=0; dpe=0; dse=0; pe=0; intg=0; hs=""
                }
                $1 == "set" {
                    n=$2; gsub(/\{/,"",n)
                    if (n==sp"src") se=1; else if (n==sp"sport") spe=1; else if (n==sp"dport") dpe=1
                    else if (n==sp"dst") dse=1; else if (n==sp"protected") pe=1; next
                }
                $1 == "chain" { n=$2; gsub(/\{/,"",n); if (n==tc) { te=1; intg=1 } else { if (n==gc) ce=1; intg=0 }; next }
                intg && /^[[:space:]]*\}[[:space:]]*$/ { intg=0; next }
                intg && index($0, "comment \"" cp) > 0 {
                    h=""
                    if (match($0, /# handle [0-9]+/)) { h=substr($0, RSTART+9); gsub(/[^0-9].*/,"",h) }
                    else if (match($0, /handle [0-9]+/)) { h=substr($0, RSTART+7); gsub(/[^0-9].*/,"",h) }
                    if (h != "") hs = (hs=="" ? h : hs " " h)
                }
                END { print te "\t" ce "\t" se "\t" spe "\t" dpe "\t" dse "\t" pe "\t" hs }
            ') || return 0
        _gd_t=$(printf '\t')
        IFS="$_gd_t" read -r _GUARD_DATAPLANE_TARGET_EXISTS _GUARD_DATAPLANE_CHAIN_EXISTS \
            _GUARD_DATAPLANE_SRC_SET_EXISTS _GUARD_DATAPLANE_SPORT_SET_EXISTS \
            _GUARD_DATAPLANE_DPORT_SET_EXISTS _GUARD_DATAPLANE_DST_SET_EXISTS \
            _GUARD_DATAPLANE_PROTECTED_SET_EXISTS _GUARD_DATAPLANE_OLD_JUMP_HANDLES <<EOF
$_gd_sum
EOF
        return 0
    fi
    nft_chain_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" && _GUARD_DATAPLANE_TARGET_EXISTS=1
    nft_chain_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_CHAIN" && _GUARD_DATAPLANE_CHAIN_EXISTS=1
    nft_set_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "${_gd_p}src" && _GUARD_DATAPLANE_SRC_SET_EXISTS=1
    nft_set_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "${_gd_p}sport" && _GUARD_DATAPLANE_SPORT_SET_EXISTS=1
    nft_set_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "${_gd_p}dport" && _GUARD_DATAPLANE_DPORT_SET_EXISTS=1
    nft_set_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "${_gd_p}dst" && _GUARD_DATAPLANE_DST_SET_EXISTS=1
    nft_set_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "${_gd_p}protected" && _GUARD_DATAPLANE_PROTECTED_SET_EXISTS=1
    [ "$_GUARD_DATAPLANE_TARGET_EXISTS" = 1 ] && _GUARD_DATAPLANE_OLD_JUMP_HANDLES=$(
        nft_rule_handles_by_comment "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" "$_GUARD_DATAPLANE_COMMENT_PREFIX" 2>/dev/null || true
    )
}

guard_dataplane_prepare() {
    _GUARD_DATAPLANE_READY=0; _GUARD_DATAPLANE_TABLE_EXISTS=0; _GUARD_DATAPLANE_TARGET_EXISTS=0; _GUARD_DATAPLANE_CHAIN_EXISTS=0
    _GUARD_DATAPLANE_SRC_SET_EXISTS=0; _GUARD_DATAPLANE_SPORT_SET_EXISTS=0; _GUARD_DATAPLANE_DPORT_SET_EXISTS=0
    _GUARD_DATAPLANE_DST_SET_EXISTS=0; _GUARD_DATAPLANE_PROTECTED_SET_EXISTS=0
    _GUARD_DATAPLANE_TARGET_HANDLE=; _GUARD_DATAPLANE_OLD_JUMP_HANDLES=; _GUARD_DATAPLANE_DIRECT_IFACE=
    _guard_dataplane_validate_env || return $?
    _GUARD_DATAPLANE_SRCS=${1:-}; _GUARD_DATAPLANE_SOURCE_PORTS=${2:-}; _GUARD_DATAPLANE_DESTINATION_PORTS=${3:-}
    _GUARD_DATAPLANE_DESTINATION_CIDRS=${4:-}; _GUARD_DATAPLANE_PROTECTED_PORTS=${5:-}
    nft_table_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" || return 0
    _GUARD_DATAPLANE_TABLE_EXISTS=1
    _guard_dataplane_capture_owned_state
    [ "${_GUARD_OC_HEALTHY:-0}" = 1 ] && [ -n "$_GUARD_DATAPLANE_SRCS" ] || return 0
    { [ -n "$_GUARD_DATAPLANE_SOURCE_PORTS" ] || [ -n "$_GUARD_DATAPLANE_DESTINATION_PORTS" ]; } && [ -n "$_GUARD_DATAPLANE_PROTECTED_PORTS" ] || return 0
    guard_dataplane_capability_mark >/dev/null 2>&1 && [ "$_GUARD_DATAPLANE_TARGET_EXISTS" = 1 ] || return 0
    _GUARD_DATAPLANE_DIRECT_IFACE=$(guard_dataplane_resolve_direct_iface 2>/dev/null) || _GUARD_DATAPLANE_DIRECT_IFACE=
    [ -n "$_GUARD_DATAPLANE_DIRECT_IFACE" ] || return 0
    _GUARD_DATAPLANE_TARGET_HANDLE=$(guard_dataplane_find_target_handle 2>/dev/null) || _GUARD_DATAPLANE_TARGET_HANDLE=
    [ -n "$_GUARD_DATAPLANE_TARGET_HANDLE" ] && _GUARD_DATAPLANE_READY=1 || true
}

guard_dataplane_ready() { [ "$_GUARD_DATAPLANE_READY" = 1 ]; }
guard_dataplane_direct_iface() { guard_dataplane_ready && printf '%s\n' "$_GUARD_DATAPLANE_DIRECT_IFACE"; }

_guard_dataplane_emit_set() {
    _gdes_n=$1; _gdes_t=$2; _gdes_ex=$3; _gdes_fl=${4:-}; shift 4
    if [ "$_gdes_ex" = 1 ]; then
        printf 'flush set %s %s %s\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gdes_n"
    else
        printf 'add set %s %s %s { type %s;%s comment "%s:set"; }\n' \
            "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gdes_n" "$_gdes_t" "${_gdes_fl:+ flags ${_gdes_fl};}" "$_GUARD_DATAPLANE_COMMENT_PREFIX"
    fi
    _gdes_csv=
    for _gdes_i in "$@"; do [ -n "$_gdes_i" ] && _gdes_csv=${_gdes_csv:+${_gdes_csv}, }${_gdes_i}; done
    [ -z "$_gdes_csv" ] || printf 'add element %s %s %s { %s }\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gdes_n" "$_gdes_csv"
}

guard_dataplane_render() {
    [ "$_GUARD_DATAPLANE_TABLE_EXISTS" = 1 ] || return 0
    _gd_p=$_GUARD_DATAPLANE_SET_PREFIX
    for _gd_h in $_GUARD_DATAPLANE_OLD_JUMP_HANDLES; do
        [ -n "$_gd_h" ] && printf 'delete rule %s %s %s handle %s\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" "$_gd_h"
    done
    if [ "$_GUARD_DATAPLANE_CHAIN_EXISTS" = 1 ]; then
        printf 'flush chain %s %s %s\ndelete chain %s %s %s\n' \
            "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_CHAIN" \
            "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_CHAIN"
    fi
    [ "$_GUARD_DATAPLANE_SRC_SET_EXISTS" = 1 ] && printf 'flush set %s %s %ssrc\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gd_p"
    [ "$_GUARD_DATAPLANE_SPORT_SET_EXISTS" = 1 ] && printf 'flush set %s %s %ssport\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gd_p"
    [ "$_GUARD_DATAPLANE_DPORT_SET_EXISTS" = 1 ] && printf 'flush set %s %s %sdport\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gd_p"
    [ "$_GUARD_DATAPLANE_DST_SET_EXISTS" = 1 ] && printf 'flush set %s %s %sdst\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gd_p"
    [ "$_GUARD_DATAPLANE_PROTECTED_SET_EXISTS" = 1 ] && printf 'flush set %s %s %sprotected\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gd_p"
    guard_dataplane_ready || return 0
    _guard_dataplane_emit_set "${_gd_p}src" ipv4_addr "$_GUARD_DATAPLANE_SRC_SET_EXISTS" interval $_GUARD_DATAPLANE_SRCS
    _guard_dataplane_emit_set "${_gd_p}protected" inet_service "$_GUARD_DATAPLANE_PROTECTED_SET_EXISTS" "" $_GUARD_DATAPLANE_PROTECTED_PORTS
    _gd_dm=
    if [ -n "$_GUARD_DATAPLANE_DESTINATION_CIDRS" ]; then
        _guard_dataplane_emit_set "${_gd_p}dst" ipv4_addr "$_GUARD_DATAPLANE_DST_SET_EXISTS" interval $_GUARD_DATAPLANE_DESTINATION_CIDRS
        _gd_dm="ip daddr @${_gd_p}dst "
    fi
    if [ -n "$_GUARD_DATAPLANE_SOURCE_PORTS" ]; then
        _guard_dataplane_emit_set "${_gd_p}sport" inet_service "$_GUARD_DATAPLANE_SPORT_SET_EXISTS" "" $_GUARD_DATAPLANE_SOURCE_PORTS
        _gd_cap=$(guard_dataplane_capability_mark) || return 1
        printf 'insert rule %s %s %s position %s meta mark 0 ip saddr @%ssrc %sudp dport != @%sprotected udp sport @%ssport meta mark set %s return comment "%s:source"\n' \
            "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" "$_GUARD_DATAPLANE_TARGET_HANDLE" \
            "$_gd_p" "$_gd_dm" "$_gd_p" "$_gd_p" "$_gd_cap" "$_GUARD_DATAPLANE_COMMENT_PREFIX"
    fi
    if [ -n "$_GUARD_DATAPLANE_DESTINATION_PORTS" ]; then
        _guard_dataplane_emit_set "${_gd_p}dport" inet_service "$_GUARD_DATAPLANE_DPORT_SET_EXISTS" "" $_GUARD_DATAPLANE_DESTINATION_PORTS
        _gd_cap=$(guard_dataplane_capability_mark) || return 1
        printf 'insert rule %s %s %s position %s meta mark 0 ip saddr @%ssrc %sudp dport != @%sprotected udp dport @%sdport meta mark set %s return comment "%s:destination"\n' \
            "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" "$_GUARD_DATAPLANE_TARGET_HANDLE" \
            "$_gd_p" "$_gd_dm" "$_gd_p" "$_gd_p" "$_gd_cap" "$_GUARD_DATAPLANE_COMMENT_PREFIX"
    fi
}

guard_dataplane_remove() {
    [ "${GUARD_DRY_RUN:-0}" != 1 ] && command -v nft >/dev/null 2>&1 || return 0
    _guard_dataplane_validate_env || return $?
    nft_table_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" || return 0
    if nft_chain_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN"; then
        nft_delete_rules_by_comment "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" "$_GUARD_DATAPLANE_COMMENT_PREFIX" || return $?
    fi
    if nft_chain_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_CHAIN"; then
        nft_delete_chain "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_CHAIN" || return $?
    fi
    for _gd_s in src sport dport dst protected; do
        nft_delete_owned_set "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "${_GUARD_DATAPLANE_SET_PREFIX}${_gd_s}" "$_GUARD_DATAPLANE_SET_PREFIX" || return $?
    done
}
