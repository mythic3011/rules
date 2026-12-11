#!/bin/sh
# Scoped gaming exceptions. Never saddr+any-UDP. Protected UDP ports are destination-only.
# Prefix: guard_game_
set -eu

_GUARD_GAME_ENABLED=1

guard_game_read_uci() {
    _GUARD_GAME_ENABLED=1
    if command -v uci_get_var >/dev/null 2>&1; then
        uci_get_var _gge openclash_guard.udp.enabled 1 2>/dev/null || _gge=1
        case $_gge in
            1|true|TRUE|True|yes|YES|on|ON|enabled|ENABLED) _GUARD_GAME_ENABLED=1 ;;
            0|false|FALSE|False|no|NO|off|OFF|disabled|DISABLED|'') _GUARD_GAME_ENABLED=0 ;;
            *) printf '%s\n' "uci: invalid bool for openclash_guard.udp.enabled: $_gge" >&2; _GUARD_GAME_ENABLED=1 ;;
        esac
    elif command -v uci >/dev/null 2>&1; then
        _GUARD_GAME_ENABLED=$(uci_get_bool openclash_guard.udp.enabled 1 2>/dev/null) || _GUARD_GAME_ENABLED=1
    fi
}

guard_game_src_ips() {
    command -v uci >/dev/null 2>&1 || return 0
    if command -v uci_get_list >/dev/null 2>&1; then _ggs_r=$(uci_get_list openclash_guard.udp.src_ip 2>/dev/null || true)
    else _ggs_nl='
'; _ggs_r=$(uci -d "$_ggs_nl" -q get openclash_guard.udp.src_ip 2>/dev/null || true); fi
    [ -n "$_ggs_r" ] || return 0
    printf '%s\n' "$_ggs_r" | LC_ALL=C awk '
        function valid_cidr(t,    pr, oct, b, i, c, o) {
            c = split(t, pr, "/"); if (c < 1 || c > 2) return 0
            if (c == 2) { b = pr[2]; if (b !~ /^[0-9]+$/ || length(b) > 2 || (length(b) > 1 && substr(b,1,1) == "0") || b + 0 > 32) return 0 }
            if (split(pr[1], oct, ".") != 4) return 0
            for (i = 1; i <= 4; i++) { o = oct[i]; if (o !~ /^[0-9]+$/ || length(o) > 3 || (length(o) > 1 && substr(o,1,1) == "0") || o + 0 > 255) return 0 }
            return 1
        }
        { for (i = 1; i <= NF; i++) { if (!valid_cidr($i)) { print "guard_game: invalid src_ip entry: " $i > "/dev/stderr"; exit 1 }; print $i } }
    '
}

guard_game_udp_source_ports() { json_list "$_GUARD_POLICY_FILE" gaming.udpSourcePorts 2>/dev/null || true; }
guard_game_protected_udp_ports() { json_list "$_GUARD_POLICY_FILE" gaming.protectedUdpPorts 2>/dev/null || true; }

guard_game_udp_destination_ports() {
    if json_has "$_GUARD_POLICY_FILE" gaming.udpDestinationPorts; then json_list "$_GUARD_POLICY_FILE" gaming.udpDestinationPorts 2>/dev/null || true
    else json_list "$_GUARD_POLICY_FILE" gaming.udpPorts 2>/dev/null || true; fi
}

guard_game_safe_udp_destination_ports() {
    json_load "$_GUARD_POLICY_FILE" >/dev/null 2>&1 || return 0
    printf '%s\n' "$_JSON_FLAT_DATA" | LC_ALL=C awk -F '\t' '
        $1 ~ /^gaming\.protectedUdpPorts\.[0-9]+$/ { prot[$2] = 1; next }
        $1 ~ /^gaming\.udpDestinationPorts\.[0-9]+$/ { split($1, p, "."); i = p[3] + 0; dest[i] = $2; if (i > md) md = i; hd = 1; next }
        $1 ~ /^gaming\.udpPorts\.[0-9]+$/ { split($1, p, "."); i = p[3] + 0; leg[i] = $2; if (i > ml) ml = i; next }
        END {
            if (hd) { for (i = 0; i <= md; i++) if ((i in dest) && !(dest[i] in prot)) print dest[i] }
            else { for (i = 0; i <= ml; i++) if ((i in leg) && !(leg[i] in prot)) print leg[i] }
        }
    '
}

_guard_game_ip_in() { _w=$1; shift; for _x in "$@"; do [ "$_x" = "$_w" ] && return 0; done; return 1; }
guard_game_source_port_enabled() { _guard_game_ip_in "$1" $(guard_game_udp_source_ports); }
guard_game_destination_port_enabled() { _guard_game_ip_in "$1" $(guard_game_udp_destination_ports); }
guard_game_direct_available() { [ "$_GUARD_GAME_ENABLED" = 1 ] && [ "${_GUARD_OC_HEALTHY:-0}" = 1 ]; }

_guard_game_dest_ok() {
    _ggd_cidrs=$(json_list "$_GUARD_POLICY_FILE" gaming.destinationCidrs 2>/dev/null) || return 1
    [ -n "$_ggd_cidrs" ] || return 0
    case $1 in ''|*[!0-9.]*) return 1 ;; esac
    _GUARD_GD_DEST=$1 _GUARD_GD_CIDRS=$_ggd_cidrs LC_ALL=C awk '
        function ipv4(v,    p, c, i, n) {
            c = split(v, p, "."); if (c != 4) return -1; n = 0
            for (i = 1; i <= 4; i++) { if (p[i] !~ /^[0-9]+$/ || length(p[i]) > 3 || p[i] + 0 > 255) return -1; n = n * 256 + p[i] }
            return n
        }
        BEGIN {
            addr = ipv4(ENVIRON["_GUARD_GD_DEST"]); if (addr < 0) exit 1
            n = split(ENVIRON["_GUARD_GD_CIDRS"], e, /[[:space:]]+/); ok = 0
            for (i = 1; i <= n; i++) {
                if (e[i] == "") continue; f = split(e[i], c, "/"); bits = 32; if (f > 2) exit 1
                if (f == 2) { if (c[2] !~ /^[0-9]+$/ || length(c[2]) > 2 || c[2] + 0 > 32) exit 1; bits = c[2] + 0 }
                net = ipv4(c[1]); if (net < 0) exit 1; blk = 2 ^ (32 - bits)
                if (int(addr / blk) == int(net / blk)) ok = 1
            }
            exit !ok
        }
    '
}

guard_game_flow_eligible() {
    guard_game_direct_available || return 1
    case $1 in udp|UDP) ;; *) return 1 ;; esac
    if [ -n "$3" ] && guard_policy_port_in_list "$3" gaming.protectedUdpPorts; then return 1; fi
    _ggf_pm=0
    [ -n "$2" ] && guard_game_source_port_enabled "$2" && _ggf_pm=1
    [ -n "$3" ] && guard_game_destination_port_enabled "$3" && _ggf_pm=1
    [ "$_ggf_pm" = 1 ] || return 1
    _ggf_srcs=$(guard_game_src_ips) || return 1; [ -n "$_ggf_srcs" ] || return 1
    _guard_game_ip_in "$4" $_ggf_srcs || return 1
    ! json_has "$_GUARD_POLICY_FILE" gaming.destinationCidrs || _guard_game_dest_ok "$5"
}

_guard_game_render_scoped() {
    guard_game_direct_available && guard_dataplane_ready || return 0
    _guard_gr_oif=$(guard_dataplane_direct_iface 2>/dev/null) || return 0
    _guard_gr_cap=$(guard_dataplane_capability_mark 2>/dev/null) || return 0
    _ggr_srcs=$_GUARD_DATAPLANE_SRCS; _ggr_sp=$_GUARD_DATAPLANE_SOURCE_PORTS; _ggr_dp=$_GUARD_DATAPLANE_DESTINATION_PORTS
    [ -n "$_guard_gr_oif" ] && [ -n "$_guard_gr_cap" ] && [ -n "$_ggr_srcs" ] || return 0
    [ -n "$_ggr_sp" ] || [ -n "$_ggr_dp" ] || return 0

    _guard_kill_add_set gaming_src ipv4_addr gaming-src interval
    _guard_kill_add_elements gaming_src $_ggr_srcs
    _ggr_dm=
    if [ -n "$_GUARD_DATAPLANE_DESTINATION_CIDRS" ]; then
        _guard_kill_add_set gaming_dst ipv4_addr gaming-dst interval
        _guard_kill_add_elements gaming_dst $_GUARD_DATAPLANE_DESTINATION_CIDRS
        _ggr_dm='ip daddr @gaming_dst '
    fi
    if [ -n "$_ggr_sp" ]; then _guard_kill_add_set gaming_udp_source inet_service gaming-udp-source; _guard_kill_add_elements gaming_udp_source $_ggr_sp; fi
    if [ -n "$_ggr_dp" ]; then _guard_kill_add_set gaming_udp_destination inet_service gaming-udp-destination; _guard_kill_add_elements gaming_udp_destination $_ggr_dp; fi

    printf 'add chain %s %s gaming_egress { type filter hook forward priority -151; policy accept; }\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE"
    if [ -n "$_ggr_sp" ]; then
        _guard_kill_add_rule gaming_egress "ip saddr @gaming_src ip daddr != @lan_rfc1918 ${_ggr_dm}udp dport != @protected_udp udp sport @gaming_udp_source meta mark != $_guard_gr_cap reject" game-udp-source-capability
        _guard_kill_add_rule gaming_egress "ip saddr @gaming_src ip daddr != @lan_rfc1918 ${_ggr_dm}meta mark $_guard_gr_cap oifname != \"$_guard_gr_oif\" udp dport != @protected_udp udp sport @gaming_udp_source reject" game-udp-source-egress
        _guard_kill_add_rule forward "ip saddr @gaming_src ${_ggr_dm}meta mark $_guard_gr_cap oifname \"$_guard_gr_oif\" udp sport @gaming_udp_source meta mark set 0 accept" game-udp-source
    fi
    if [ -n "$_ggr_dp" ]; then
        _guard_kill_add_rule gaming_egress "ip saddr @gaming_src ip daddr != @lan_rfc1918 ${_ggr_dm}udp dport @gaming_udp_destination meta mark != $_guard_gr_cap reject" game-udp-destination-capability
        _guard_kill_add_rule gaming_egress "ip saddr @gaming_src ip daddr != @lan_rfc1918 ${_ggr_dm}meta mark $_guard_gr_cap oifname != \"$_guard_gr_oif\" udp dport @gaming_udp_destination reject" game-udp-destination-egress
        _guard_kill_add_rule forward "ip saddr @gaming_src ${_ggr_dm}meta mark $_guard_gr_cap oifname \"$_guard_gr_oif\" udp dport @gaming_udp_destination meta mark set 0 accept" game-udp-destination
    fi
}

guard_game_render() {
    _ggs=$(guard_game_src_ips) || return 1
    _ggc=$(json_list "$_GUARD_POLICY_FILE" gaming.destinationCidrs 2>/dev/null) || return 1
    guard_dataplane_prepare "$_ggs" "$(guard_game_udp_source_ports)" "$(guard_game_safe_udp_destination_ports)" "$_ggc" "$(guard_game_protected_udp_ports)" || return $?
    _guard_game_render_scoped || return $?
    guard_dataplane_render
}
