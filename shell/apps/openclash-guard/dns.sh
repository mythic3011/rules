#!/bin/sh
# DNS backend detection. Never starts, enables, or restarts dnsmasq.
# Prefix: guard_dns_
set -eu

_GUARD_DNS_NAMES="adguardhome AdGuardHome adguard-home"
_GUARD_DNS_MSQ_PORT=53

guard_dns_agh_name() {
    for _gda_c in $_GUARD_DNS_NAMES; do
        svc_exists "$_gda_c" && { printf '%s\n' "$_gda_c"; return 0; }
    done
    return 1
}

_guard_dns_read_port() {
    _GUARD_DNS_MSQ_PORT=
    if command -v uci_get_var >/dev/null 2>&1; then
        uci_get_var _GUARD_DNS_MSQ_PORT 'dhcp.@dnsmasq[0].port' "" 2>/dev/null || _GUARD_DNS_MSQ_PORT=
        [ -n "$_GUARD_DNS_MSQ_PORT" ] || uci_get_var _GUARD_DNS_MSQ_PORT dhcp.dnsmasq.port "" 2>/dev/null || _GUARD_DNS_MSQ_PORT=
    elif command -v uci >/dev/null 2>&1; then
        _GUARD_DNS_MSQ_PORT=$(uci_get_default 'dhcp.@dnsmasq[0].port' "" 2>/dev/null) || _GUARD_DNS_MSQ_PORT=
        [ -n "$_GUARD_DNS_MSQ_PORT" ] || _GUARD_DNS_MSQ_PORT=$(uci_get_default dhcp.dnsmasq.port "" 2>/dev/null) || _GUARD_DNS_MSQ_PORT=
    fi
    _GUARD_DNS_MSQ_PORT=${_GUARD_DNS_MSQ_PORT:-53}
}

guard_dns_dnsmasq_port() { _guard_dns_read_port; printf '%s\n' "$_GUARD_DNS_MSQ_PORT"; }

guard_dns_domain_set_backend() {
    _gdd_be=${1:-}
    [ -n "$_gdd_be" ] || _gdd_be=$(guard_dns_backend)
    # adguardhome resolver-sync is not implemented; do not claim dest-set protection.
    [ "$_gdd_be" = dnsmasq ] && printf 'dnsmasq-nftset\n' || printf 'unavailable\n'
}

guard_dns_detect() {
    _GUARD_DNS_AGH_ENABLED=0; _GUARD_DNS_AGH_RUNNING=0
    _GUARD_DNS_MSQ_ENABLED=0; _GUARD_DNS_MSQ_RUNNING=0
    if _gdd_agh=$(guard_dns_agh_name 2>/dev/null); then
        svc_enabled "$_gdd_agh" && _GUARD_DNS_AGH_ENABLED=1
        svc_running "$_gdd_agh" && _GUARD_DNS_AGH_RUNNING=1
    fi
    if svc_exists dnsmasq; then
        svc_enabled dnsmasq && _GUARD_DNS_MSQ_ENABLED=1
        svc_running dnsmasq && _GUARD_DNS_MSQ_RUNNING=1
    fi
    if [ "$_GUARD_DNS_AGH_ENABLED" = 1 ] && [ "$_GUARD_DNS_AGH_RUNNING" = 1 ]; then
        _GUARD_DNS_BACKEND=adguardhome
    elif [ "$_GUARD_DNS_MSQ_ENABLED" = 1 ] && [ "$_GUARD_DNS_MSQ_RUNNING" = 1 ]; then
        _guard_dns_read_port
        [ "$_GUARD_DNS_MSQ_PORT" != 0 ] && _GUARD_DNS_BACKEND=dnsmasq || _GUARD_DNS_BACKEND=none
    else
        _GUARD_DNS_BACKEND=none
    fi
    [ "$_GUARD_DNS_BACKEND" = dnsmasq ] && _GUARD_DNS_DOMAIN_SET=dnsmasq-nftset || _GUARD_DNS_DOMAIN_SET=unavailable
}

guard_dns_backend() { guard_dns_detect; printf '%s\n' "$_GUARD_DNS_BACKEND"; }
