#!/bin/sh
# Directory lock with timeout using atomic mkdir.
# Prefix: lock_
set -eu

_lock_refuse_path() {
    case ${1:-} in
        ''|/|.|..|/tmp|/var|/var/lock|/etc|/usr|/home|/root) printf '%s\n' "lock: refused path: ${1:-<empty>}" >&2; return 2 ;;
    esac
}

_lock_try_steal() {
    [ -d "$1" ] || return 1
    if [ ! -f "$1/pid" ]; then
        for _l_p in "$1"/pid.*; do [ -e "$_l_p" ] && return 1; done
        rmdir "$1" 2>/dev/null && return 0 || return 1
    fi
    _l_pid=$(cat "$1/pid" 2>/dev/null) || _l_pid=
    case $_l_pid in ''|*[!0-9]*) ;; *) kill -0 "$_l_pid" 2>/dev/null && return 1 ;; esac
    rm -f "$1/pid"
    rmdir "$1" 2>/dev/null && return 0 || return 1
}

_lock_claim() {
    mkdir "$1" 2>/dev/null || return 1
    _l_tmp="$1/pid.$$"
    printf '%s\n' "$$" > "$_l_tmp" && mv -f "$_l_tmp" "$1/pid" && return 0
    rm -f "$_l_tmp" 2>/dev/null || true; rmdir "$1" 2>/dev/null || true
    return 1
}

lock_acquire() {
    _l_path=${1:-}; _l_to=${2:-30}
    _lock_refuse_path "$_l_path" || return $?
    case $_l_to in ''|*[!0-9]*) printf '%s\n' "lock: invalid timeout: $_l_to" >&2; return 2 ;; esac
    _l_elapsed=0
    while :; do
        _lock_claim "$_l_path" && return 0
        _lock_try_steal "$_l_path" || true
        _lock_claim "$_l_path" && return 0
        [ "$_l_elapsed" -lt "$_l_to" ] || { printf '%s\n' "lock_acquire: timeout waiting for $_l_path" >&2; return 1; }
        sleep 1; _l_elapsed=$((_l_elapsed + 1))
    done
}

lock_release() {
    _l_path=${1:-}; _lock_refuse_path "$_l_path" || return $?
    [ -d "$_l_path" ] || return 0
    _l_pid=
    [ -f "$_l_path/pid" ] && _l_pid=$(cat "$_l_path/pid" 2>/dev/null) || _l_pid=
    [ -z "$_l_pid" ] || [ "$_l_pid" = "$$" ] || { printf '%s\n' "lock_release: lock owned by pid $_l_pid" >&2; return 1; }
    rm -f "$_l_path/pid"; rmdir "$_l_path" 2>/dev/null || true
}

lock_is_held() {
    _l_path=${1:-}; _lock_refuse_path "$_l_path" || return $?
    [ -d "$_l_path" ] && [ -f "$_l_path/pid" ] || return 1
    _l_pid=$(cat "$_l_path/pid" 2>/dev/null) || return 1
    case $_l_pid in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_l_pid" 2>/dev/null
}
