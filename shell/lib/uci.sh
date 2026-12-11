#!/bin/sh
# Thin UCI wrappers with package preload cache. Failures are never hidden.
# Prefix: uci_
set -eu

_UCI_NL='
'
_UCI_CACHE_PKGS=' '
_UCI_CACHE_DATA=
_UCI_SHOW_OK=1
_UCI_BATCH_OK=1

uci_cache_clear() {
    _UCI_CACHE_PKGS=' '
    _UCI_CACHE_DATA=
}

_uci_require() {
    if ! command -v uci >/dev/null 2>&1; then
        printf '%s\n' "uci: command not found" >&2
        return 127
    fi
    if [ -z "${1:-}" ]; then
        printf '%s\n' "uci: missing option" >&2
        return 2
    fi
}

uci_preload() {
    [ -n "${1:-}" ] && [ "$_UCI_SHOW_OK" = 1 ] || return 0
    command -v uci >/dev/null 2>&1 || return 127
    case $_UCI_CACHE_PKGS in *" $1 "*) return 0 ;; esac
    _uci_pl_rc=0
    _uci_pl_out=$(uci show "$1" 2>&1) || _uci_pl_rc=$?
    if [ "$_uci_pl_rc" -eq 0 ]; then
        _UCI_CACHE_PKGS="${_UCI_CACHE_PKGS}$1 "
        [ -z "$_uci_pl_out" ] || _UCI_CACHE_DATA="${_UCI_CACHE_DATA}${_uci_pl_out}${_UCI_NL}"
        return 0
    fi
    case $_uci_pl_out in
        *"Entry not found"*) _UCI_CACHE_PKGS="${_UCI_CACHE_PKGS}$1 " ;;
        *) _UCI_SHOW_OK=0 ;;
    esac
    return 0
}

_uci_cache_lookup() {
    _uci_cl_opt=$1
    _uci_cl_delim=$2
    _UCI_VAL=
    case $_UCI_CACHE_PKGS in *" ${_uci_cl_opt%%.*} "*) ;; *) return 2 ;; esac
    _uci_cl_hay="${_UCI_NL}${_UCI_CACHE_DATA}"
    case $_uci_cl_hay in *"${_UCI_NL}${_uci_cl_opt}="*) ;; *) return 1 ;; esac
    _uci_cl_raw=${_uci_cl_hay#*"${_UCI_NL}${_uci_cl_opt}="}
    _uci_cl_raw=${_uci_cl_raw%%"$_UCI_NL"*}
    case $_uci_cl_raw in
        *"'\\''"*) return 2 ;;
        \'*\')
            _uci_cl_raw=${_uci_cl_raw#\'}
            _uci_cl_raw=${_uci_cl_raw%\'}
            _uci_cl_out=
            while :; do
                case $_uci_cl_raw in
                    *"' '"*)
                        _uci_cl_out="${_uci_cl_out}${_uci_cl_raw%%"' '"*}${_uci_cl_delim}"
                        _uci_cl_raw=${_uci_cl_raw#*"' '"}
                        ;;
                    *)
                        _UCI_VAL="${_uci_cl_out}${_uci_cl_raw}"
                        return 0
                        ;;
                esac
            done
            ;;
        *) _UCI_VAL=$_uci_cl_raw; return 0 ;;
    esac
}

uci_get() {
    _uci_require "$1" || return $?
    _uci_rc=0
    _uci_cache_lookup "$1" ' ' || _uci_rc=$?
    [ "$_uci_rc" -eq 0 ] && { printf '%s\n' "$_UCI_VAL"; return 0; }
    [ "$_uci_rc" -eq 1 ] && { printf '%s\n' "uci: Entry not found" >&2; return 1; }
    uci get "$1"
}

uci_get_var() {
    _uci_gv_out=${1:-}; _uci_gv_opt=${2:-}
    case $_uci_gv_out in ''|*[!A-Za-z0-9_]*|[0-9]*) printf '%s\n' "uci: invalid output var" >&2; return 2 ;; esac
    _uci_require "$_uci_gv_opt" || return $?
    _uci_rc=0; _UCI_VAL=
    _uci_cache_lookup "$_uci_gv_opt" ' ' || _uci_rc=$?
    if [ "$_uci_rc" -eq 0 ]; then
        :
    elif [ "$_uci_rc" -eq 2 ] && _UCI_VAL=$(uci -q get "$_uci_gv_opt"); then
        :
    elif [ "$#" -ge 3 ]; then
        _UCI_VAL=$3
    else
        eval "$_uci_gv_out="
        return 1
    fi
    eval "$_uci_gv_out=\$_UCI_VAL"
}

uci_get_default() {
    _uci_require "$1" || return $?
    _uci_rc=0
    _uci_cache_lookup "$1" ' ' || _uci_rc=$?
    [ "$_uci_rc" -eq 0 ] && { printf '%s\n' "$_UCI_VAL"; return 0; }
    if [ "$_uci_rc" -eq 2 ] && _uci_gd_val=$(uci -q get "$1"); then
        printf '%s\n' "$_uci_gd_val"
        return 0
    fi
    printf '%s\n' "${2:-}"
}

uci_get_bool() {
    _uci_require "$1" || return $?
    _uci_rc=0; _uci_gb_raw=
    _uci_cache_lookup "$1" ' ' || _uci_rc=$?
    if [ "$_uci_rc" -eq 0 ]; then
        _uci_gb_raw=$_UCI_VAL
    elif [ "$_uci_rc" -eq 2 ] && _uci_gb_raw=$(uci -q get "$1"); then
        :
    elif [ "$#" -ge 2 ]; then
        _uci_gb_raw=$2
    else
        return 1
    fi
    case $_uci_gb_raw in
        1|true|TRUE|True|yes|YES|on|ON|enabled|ENABLED) printf '1\n' ;;
        0|false|FALSE|False|no|NO|off|OFF|disabled|DISABLED|'') printf '0\n' ;;
        *) printf '%s\n' "uci: invalid bool for $1: $_uci_gb_raw" >&2; return 1 ;;
    esac
}

uci_get_list() {
    _uci_require "$1" || return $?
    _uci_rc=0
    _uci_cache_lookup "$1" "$_UCI_NL" || _uci_rc=$?
    [ "$_uci_rc" -eq 0 ] && { printf '%s\n' "$_UCI_VAL"; return 0; }
    [ "$_uci_rc" -eq 1 ] && { printf '%s\n' "uci: Entry not found" >&2; return 1; }
    uci -d "$_UCI_NL" get "$1"
}

uci_set() {
    _uci_require "$1" || return $?
    [ "$#" -ge 2 ] || { printf '%s\n' "uci_set: missing value" >&2; return 2; }
    uci_cache_clear
    uci set "$1=$2"
}

uci_add_list() {
    _uci_require "$1" || return $?
    [ "$#" -ge 2 ] || { printf '%s\n' "uci_add_list: missing value" >&2; return 2; }
    uci_cache_clear
    uci add_list "$1=$2"
}

uci_delete() {
    _uci_require "$1" || return $?
    uci_cache_clear
    uci -q delete "$1" || true
}

uci_commit_if_changed() {
    command -v uci >/dev/null 2>&1 || { printf '%s\n' "uci: command not found" >&2; return 127; }
    uci_cache_clear
    if [ -n "${1:-}" ]; then
        _uci_cif_changes=$(uci changes "$1") || return $?
        [ -n "$_uci_cif_changes" ] || return 0
        uci commit "$1"
    else
        _uci_cif_changes=$(uci changes) || return $?
        [ -n "$_uci_cif_changes" ] || return 0
        uci commit
    fi
}

uci_batch_apply() {
    command -v uci >/dev/null 2>&1 || { printf '%s\n' "uci: command not found" >&2; return 127; }
    uci_cache_clear
    _uci_ba_in=$(cat)
    [ -n "$_uci_ba_in" ] || return 0
    if [ "$_UCI_BATCH_OK" = 1 ]; then
        _uci_ba_rc=0
        _uci_ba_err=$(printf '%s\n' "$_uci_ba_in" | uci batch 2>&1) || _uci_ba_rc=$?
        [ "$_uci_ba_rc" -eq 0 ] && return 0
        case $_uci_ba_err in
            *"unknown command"*) _UCI_BATCH_OK=0 ;;
            *) printf '%s\n' "$_uci_ba_err" >&2; return "$_uci_ba_rc" ;;
        esac
    fi
    _uci_ba_oldifs=$IFS; IFS=$_UCI_NL
    for _uci_ba_line in $_uci_ba_in; do
        IFS=$_uci_ba_oldifs
        [ -n "$_uci_ba_line" ] || continue
        case $_uci_ba_line in
            'set '*) uci set "${_uci_ba_line#set }" ;;
            'add_list '*) uci add_list "${_uci_ba_line#add_list }" ;;
            'delete '*) uci -q delete "${_uci_ba_line#delete }" || true ;;
            'commit '*) uci commit "${_uci_ba_line#commit }" ;;
            commit) uci commit ;;
            *) return 2 ;;
        esac
    done
    IFS=$_uci_ba_oldifs
}
