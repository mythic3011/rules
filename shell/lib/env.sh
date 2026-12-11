#!/bin/sh
# Generic environment helpers (bool/int/default).
# Prefix: env_
set -eu

_env_valid_name() {
    case $1 in
        ''|*[!A-Za-z0-9_]*|[0-9]*) printf '%s\n' "env: invalid variable name: $1" >&2; return 2 ;;
    esac
}

env_is_set() {
    _env_valid_name "$1" || return $?
    eval "[ \"\${$1+set}\" = set ]"
}

env_get() {
    _env_valid_name "$1" || return $?
    if eval "[ \"\${$1+set}\" = set ]"; then eval "printf '%s\\n' \"\${$1}\""; return 0; fi
    [ "$#" -ge 2 ] || return 1
    printf '%s\n' "$2"
}

env_default() {
    _env_valid_name "$1" || return $?
    eval "_env_dv=\${$1:-}"
    [ -n "$_env_dv" ] && printf '%s\n' "$_env_dv" || printf '%s\n' "$2"
}

env_bool() {
    _env_raw=$(env_get "$@") || return $?
    case $_env_raw in
        1|true|TRUE|True|yes|YES|Yes|on|ON|On|y|Y) printf '1\n' ;;
        0|false|FALSE|False|no|NO|No|off|OFF|Off|n|N|'') printf '0\n' ;;
        *) printf '%s\n' "env: invalid bool: $_env_raw" >&2; return 1 ;;
    esac
}

env_int() {
    _env_raw=$(env_get "$@") || return $?
    _env_chk=$_env_raw
    case $_env_chk in [+-]*) _env_chk=${_env_chk#?} ;; esac
    case $_env_chk in
        ''|*[!0-9]*) printf '%s\n' "env: invalid int: $_env_raw" >&2; return 1 ;;
    esac
    printf '%s\n' "$_env_raw"
}
