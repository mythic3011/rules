#!/bin/sh
# Shared invocation context cache and temp/lock lifecycle for openclash-guard.
# Prefix: guard_ctx_
set -eu

_GUARD_CTX_UCI_READY=0
_GUARD_CTX_ENV_READY=0
_GUARD_CTX_TEMPS=

guard_ctx_invalidate() { _GUARD_CTX_UCI_READY=0; _GUARD_CTX_ENV_READY=0; }

guard_ctx_ensure_uci() {
    [ "${_GUARD_CTX_UCI_READY:-0}" = 1 ] && return 0
    if command -v uci_preload >/dev/null 2>&1; then
        for _gcu_p in openclash_guard dhcp firewall openclash; do uci_preload "$_gcu_p" || true; done
    fi
    command -v guard_kill_read_uci >/dev/null 2>&1 && guard_kill_read_uci
    command -v guard_game_read_uci >/dev/null 2>&1 && guard_game_read_uci
    _GUARD_CTX_UCI_READY=1
}

guard_ctx_ensure_env() {
    guard_ctx_ensure_uci
    [ "${_GUARD_CTX_ENV_READY:-0}" = 1 ] && return 0
    _gc_d=${_GUARD_NET_DIRECT_REGION:-}; _gc_p=${_GUARD_PROXY_REGION:-}; _gc_ph=${_GUARD_PROXY_HEALTHY:-0}
    guard_env_detect
    if [ "${_GUARD_PREFLIGHT_COMPLETE:-0}" = 1 ]; then
        _GUARD_NET_DIRECT_REGION=$_gc_d; _GUARD_PROXY_REGION=$_gc_p; _GUARD_PROXY_HEALTHY=$_gc_ph
    fi
    _GUARD_CTX_ENV_READY=1
}

guard_ctx_register_temp() {
    [ -n "${1:-}" ] || return 0
    _GUARD_CTX_TEMPS=${_GUARD_CTX_TEMPS:+${_GUARD_CTX_TEMPS}
}${1}
}

guard_ctx_cleanup() {
    if [ -n "${_GUARD_CTX_TEMPS:-}" ]; then
        _gc_old=$IFS; IFS='
'
        for _gc_i in $_GUARD_CTX_TEMPS; do
            [ -z "$_gc_i" ] && continue
            if [ -d "$_gc_i" ]; then rm -rf "$_gc_i" 2>/dev/null || true
            elif [ -e "$_gc_i" ]; then rm -f "$_gc_i" 2>/dev/null || true; fi
        done
        IFS=$_gc_old; _GUARD_CTX_TEMPS=
    fi
    command -v guard_preflight_cleanup >/dev/null 2>&1 && guard_preflight_cleanup || true
    command -v _guard_lock_release >/dev/null 2>&1 && _guard_lock_release || true
}
