#!/bin/sh
# Remove stale project-owned nft/dnsmasq artifacts from apply_ai_failclosed.sh.
# Prefix: guard_migrate_
set -eu

_GUARD_STALE_COMMENT=rules-ai-failclosed; _GUARD_STALE_CHAIN=rules_ai_failclosed; _GUARD_STALE_SET_PREFIX=rules_ai
_GUARD_STALE_CONF=rules-ai-failclosed.conf
_GUARD_STALE_PROVIDERS="chatgpt copilot claude gemini notebooklm perplexity grok poe"

guard_migrate_dnsmasq_conf() {
    if [ -n "${GUARD_STALE_CONF_DIRS:-}" ]; then _gmd_dirs=$GUARD_STALE_CONF_DIRS
    else _gmd_dirs="/tmp/dnsmasq.d /etc/dnsmasq.d"; for _d in /tmp/dnsmasq.*.d; do [ -d "$_d" ] && _gmd_dirs="$_gmd_dirs $_d"; done; fi
    for _d in $_gmd_dirs; do [ -n "$_d" ] && [ -f "$_d/$_GUARD_STALE_CONF" ] && rm -f "$_d/$_GUARD_STALE_CONF"; done
}

guard_migrate_nft() {
    [ "$_GUARD_NFT_AVAILABLE" = 1 ] || return 0
    nft_chain_exists inet fw4 forward 2>/dev/null && nft_delete_rules_by_comment inet fw4 forward "$_GUARD_STALE_COMMENT" 2>/dev/null || true
    nft_chain_exists inet fw4 "$_GUARD_STALE_CHAIN" 2>/dev/null && nft_delete_chain inet fw4 "$_GUARD_STALE_CHAIN" 2>/dev/null || true
    for _p in $_GUARD_STALE_PROVIDERS; do
        nft_delete_owned_set inet fw4 "${_GUARD_STALE_SET_PREFIX}_${_p}_v4" "$_GUARD_STALE_SET_PREFIX" 2>/dev/null || true
        nft_delete_owned_set inet fw4 "${_GUARD_STALE_SET_PREFIX}_${_p}_v6" "$_GUARD_STALE_SET_PREFIX" 2>/dev/null || true
    done
}

guard_migrate_stale() { guard_migrate_nft; guard_migrate_dnsmasq_conf; }
