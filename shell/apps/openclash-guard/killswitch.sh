#!/bin/sh
# Persistent inet table independent of disposable OpenClash/fw4 chains.
# Prefix: guard_kill_
set -eu

_GUARD_UCI_ENABLED=1; _GUARD_UCI_MODE=auto; _GUARD_UCI_KILL_SWITCH=1; _GUARD_UCI_DNS_KILL_SWITCH=0
_GUARD_NFT_TABLE_EXISTS=0

_guard_kill_validate_env() {
    case ${_GUARD_NFT_FAMILY:-} in inet|ip|ip6) ;; *) printf '%s\n' "guard_kill: invalid nft family: ${_GUARD_NFT_FAMILY:-}" >&2; return 2 ;; esac
    case ${_GUARD_NFT_TABLE:-} in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) printf '%s\n' "guard_kill: invalid nft table: ${_GUARD_NFT_TABLE:-}" >&2; return 2 ;; esac
    case ${_GUARD_NFT_PREFIX:-} in ''|*[!A-Za-z0-9_.:-]*) printf '%s\n' "guard_kill: invalid nft comment prefix: ${_GUARD_NFT_PREFIX:-}" >&2; return 2 ;; esac
}

_guard_kill_comment() { printf '%s:%s' "$_GUARD_NFT_PREFIX" "$1"; }

_guard_kill_uci_bool() {
    if command -v uci_get_var >/dev/null 2>&1; then
        uci_get_var _gkub "$1" "$2" 2>/dev/null || _gkub=$2
        case $_gkub in
            1|true|TRUE|True|yes|YES|on|ON|enabled|ENABLED) printf '1' ;;
            0|false|FALSE|False|no|NO|off|OFF|disabled|DISABLED|'') printf '0' ;;
            *) printf '%s\n' "uci: invalid bool for $1: $_gkub" >&2; printf '%s' "$2" ;;
        esac
    else
        uci_get_bool "$1" "$2" 2>/dev/null || printf '%s' "$2"
    fi
}

guard_kill_read_uci() {
    _GUARD_UCI_ENABLED=1; _GUARD_UCI_MODE=auto; _GUARD_UCI_KILL_SWITCH=1; _GUARD_UCI_DNS_KILL_SWITCH=0
    command -v uci >/dev/null 2>&1 || return 0
    _GUARD_UCI_ENABLED=$(_guard_kill_uci_bool openclash_guard.main.enabled 1)
    _GUARD_UCI_KILL_SWITCH=$(_guard_kill_uci_bool openclash_guard.main.kill_switch 1)
    _GUARD_UCI_DNS_KILL_SWITCH=$(_guard_kill_uci_bool openclash_guard.main.dns_kill_switch 0)
    if command -v uci_get_var >/dev/null 2>&1; then
        uci_get_var _GUARD_UCI_MODE openclash_guard.main.mode auto 2>/dev/null || _GUARD_UCI_MODE=auto
    else
        _GUARD_UCI_MODE=$(uci_get_default openclash_guard.main.mode auto 2>/dev/null) || _GUARD_UCI_MODE=auto
    fi
}

_guard_kill_add_set() {
    printf 'add set %s %s %s { type %s;%s comment "%s:%s"; }\n' \
        "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" "$1" "$2" "${4:+ flags ${4};}" "$_GUARD_NFT_PREFIX" "$3"
}

_guard_kill_add_elements() {
    _gka_n=$1; shift; _gka_csv=
    for _gka_i in "$@"; do [ -n "$_gka_i" ] && _gka_csv=${_gka_csv:+${_gka_csv}, }${_gka_i}; done
    [ -z "$_gka_csv" ] || printf 'add element %s %s %s { %s }\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" "$_gka_n" "$_gka_csv"
}

_guard_kill_add_rule() {
    printf 'add rule %s %s %s %s comment "%s:%s"\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" "$1" "$2" "$_GUARD_NFT_PREFIX" "$3"
}

guard_kill_delete_table() {
    _guard_kill_validate_env || return $?
    [ "$_GUARD_NFT_AVAILABLE" = 1 ] || return 0
    command -v guard_dataplane_remove >/dev/null 2>&1 && { guard_dataplane_remove || return $?; }
    nft_table_exists "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" && nft_delete_table "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" || true
}

guard_kill_render() {
    _guard_kill_validate_env || return $?
    [ "${_GUARD_NFT_TABLE_EXISTS:-0}" = 1 ] && printf 'flush table %s %s\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" || \
        printf 'add table %s %s\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE"
    _guard_kill_add_set lan_rfc1918 ipv4_addr lan interval
    _guard_kill_add_elements lan_rfc1918 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16
    _guard_kill_add_set protected_udp inet_service protected-udp
    _gku_p=$(json_list "$_GUARD_POLICY_FILE" gaming.protectedUdpPorts 2>/dev/null) || _gku_p=
    case " $_gku_p " in *" 443 "*) ;; *) _gku_p="$_gku_p 443" ;; esac
    _guard_kill_add_elements protected_udp $_gku_p
    printf 'add chain %s %s input { type filter hook input priority -150; policy accept; }\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE"
    printf 'add chain %s %s forward { type filter hook forward priority -150; policy accept; }\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE"
    _guard_kill_add_rule input 'ct state established,related accept' est-in
    [ "$_GUARD_UCI_DNS_KILL_SWITCH" = 1 ] && {
        _guard_kill_add_rule input 'iifname != "lo" udp dport 53 reject' dns-ks
        _guard_kill_add_rule input 'iifname != "lo" tcp dport 53 reject' dns-ks-tcp
    }
    _guard_kill_add_rule forward 'ct state established,related accept' est
    _guard_kill_add_rule forward 'iifname "lo" accept' lo
    _guard_kill_add_rule forward 'udp dport { 67, 68 } accept' dhcp
    _guard_kill_add_rule forward 'ip daddr @lan_rfc1918 accept' lan-dst
    _guard_kill_add_rule forward 'udp dport @protected_udp reject' protected-udp
}

_guard_kill_openclash_tunnel_mark() {
    _f=${GUARD_OPENCLASH_NFT_FAMILY:-inet}; _t=${GUARD_OPENCLASH_NFT_TABLE:-fw4}; _c=${GUARD_OPENCLASH_MANGLE_CHAIN:-openclash_mangle}
    case $_f in inet|ip|ip6) ;; *) return 1 ;; esac
    case $_t in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) return 1 ;; esac
    case $_c in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) return 1 ;; esac
    if command -v nft_list_chain >/dev/null 2>&1; then _l=$(nft_list_chain "$_f" "$_t" "$_c" 2>/dev/null) || return 1
    else _l=$(nft -a list chain "$_f" "$_t" "$_c" 2>/dev/null) || return 1; fi
    printf '%s\n' "$_l" | awk '
        ($0 ~ /ip protocol udp/ || $0 ~ /meta l4proto udp/) && $0 ~ /meta mark set 0x[0-9A-Fa-f]+/ && \
        $0 !~ /saddr|daddr|sport|dport|iifname|oifname/ {
            if (match($0, /meta mark set 0x[0-9A-Fa-f]+/)) {
                h = tolower(substr($0, RSTART + 14, RLENGTH - 14)); sub(/^0x/, "", h)
                if (h ~ /^[0-9a-f]+$/ && length(h) <= 8) { sub(/^0+/, "", h); seen["0x" (h == "" ? "0" : h)] = 1 }
            }
        }
        END { c = 0; for (v in seen) { c++; r = v }; if (c == 1) print r }
    '
}

_guard_kill_openclash_tunnel_ifaces() {
    command -v ip >/dev/null 2>&1 || return 1
    _gki_seen=' '; _gki_f=0
    for _gki_i in ${GUARD_OPENCLASH_TUN_IFACES:-utun Meta utun0}; do
        case $_gki_i in ''|*[!A-Za-z0-9_.:@-]*) continue ;; esac
        case $_gki_seen in *" $_gki_i "*) continue ;; esac
        ip link show dev "$_gki_i" >/dev/null 2>&1 || continue
        printf '%s\n' "$_gki_i"; _gki_seen="$_gki_seen$_gki_i "; _gki_f=1
    done
    [ "$_gki_f" = 1 ]
}

guard_kill_render_tunnel_egress() {
    [ "${_GUARD_OC_HEALTHY:-0}" = 1 ] && [ "${_GUARD_NFT_AVAILABLE:-0}" = 1 ] || return 0
    _gke_m=$(_guard_kill_openclash_tunnel_mark) && [ -n "$_gke_m" ] || return 0
    _gke_ifs=$(_guard_kill_openclash_tunnel_ifaces) || return 0
    for _gke_if in $_gke_ifs; do _guard_kill_add_rule forward "meta mark $_gke_m oifname \"$_gke_if\" accept" tunnel-egress; done
}

guard_kill_render_final() {
    [ "$_GUARD_POLICY_ENFORCEMENT" = reject ] || return 0
    guard_kill_render_tunnel_egress
    _guard_kill_add_rule forward reject kill-switch
}

guard_kill_apply_batch() {
    [ -n "${1:-}" ] && [ -f "$1" ] || { printf '%s\n' "guard_kill_apply_batch: missing batch" >&2; return 2; }
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && { cat "$1"; return 0; }
    [ "$_GUARD_NFT_AVAILABLE" = 1 ] || { printf '%s\n' "guard_kill: nft not available" >&2; return 1; }
    nft_apply_batch "$1"
}
