#!/bin/sh
# OpenWrt init.d observation helpers. Lifecycle mutation requires --mutate.
# Prefix: svc_
set -eu

_svc_path() {
    case $1 in ''|*/*|.*|*..*) printf '%s\n' "svc: invalid service name: $1" >&2; return 2 ;; esac
    printf '%s/%s\n' "${SVC_INITD_DIR:-/etc/init.d}" "$1"
}

svc_exists() { _svc_p=$(_svc_path "$1") || return $?; [ -x "$_svc_p" ]; }
svc_enabled() { svc_exists "$1" && "$(_svc_path "$1")" enabled >/dev/null 2>&1; }

svc_running() {
    svc_exists "$1" || return 1
    _svc_p=$(_svc_path "$1")
    "$_svc_p" running >/dev/null 2>&1 && return 0
    _svc_rc=0; _svc_out=$("$_svc_p" status 2>/dev/null) || _svc_rc=$?
    case $_svc_out in
        *"not running"*|*"inactive"*|*"stopped"*) return 1 ;;
        *"running"*|*"active"*) return 0 ;;
    esac
    [ "$_svc_rc" -eq 0 ]
}

svc_status() {
    _svc_path "$1" >/dev/null || return $?
    svc_exists "$1" || { printf 'missing\n'; return 1; }
    svc_running "$1" && printf 'running\n' || printf 'stopped\n'
}

_svc_action() {
    _svc_act=$1; shift
    [ "${1:-}" = "--mutate" ] || { printf '%s\n' "svc: refusing to change service lifecycle without --mutate" >&2; return 2; }
    shift
    svc_exists "${1:-}" || { printf '%s\n' "svc: service not found: ${1:-}" >&2; return 1; }
    "$(_svc_path "$1")" "$_svc_act"
}

svc_restart() { _svc_action restart "$@"; }
svc_enable() { _svc_action enable "$@"; }
