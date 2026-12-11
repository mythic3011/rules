#!/bin/sh
# HTTP fetch with temp + optional validate + atomic replace.
# Prefix: fetch_
set -eu

_fetch_timeout_secs() {
    _fetch_to=${1:-${FETCH_TIMEOUT:-30}}
    case $_fetch_to in ''|*[!0-9]*) printf '%s\n' "fetch: invalid timeout: $_fetch_to" >&2; return 2 ;; esac
    printf '%s\n' "$_fetch_to"
}

_fetch_http_curl() {
    _fc_u=$1; _fc_o=$2; _fc_t=$3; _fc_h=${4:-0}; _fc_m=${5:-}
    if [ "$_fc_h" = 1 ]; then
        case $_fc_u in https://*) ;; *) printf '%s\n' "fetch: secure fetch requires an HTTPS URL" >&2; return 2 ;; esac
        (
            ulimit -f "$(((_fc_m + 511) / 512))"
            curl -fLSs --max-redirs 0 --proto '=https' --proto-redir '=https' --tlsv1.2 \
                --max-filesize "$_fc_m" --connect-timeout "$_fc_t" --max-time "$_fc_t" -o "$_fc_o" "$_fc_u"
        )
        return $?
    fi
    curl -fLSs --connect-timeout "$_fc_t" --max-time "$_fc_t" -o "$_fc_o" "$_fc_u"
}

_fetch_http_wget() {
    [ "${4:-0}" = 1 ] && { printf '%s\n' "fetch: HTTPS-only redirect enforcement requires curl" >&2; return 127; }
    wget -q -O "$2" -T "$3" "$1"
}

_fetch_mode_run() {
    _fm_mode=$1; _fm_url=$2; _fm_out=$3; _fm_t=$4; _fm_p=${5:-}; _fm_a=${6:-}
    _fm_tmp=$(file_mktemp "$(dirname "$_fm_out")") || return 1
    _fm_rc=0
    case $_fm_mode in
        direct)
            if command -v curl >/dev/null 2>&1; then
                curl -fLSs --noproxy '*' --proxy '' --connect-timeout "$_fm_t" --max-time "$_fm_t" -o "$_fm_tmp" "$_fm_url" || _fm_rc=$?
            elif command -v wget >/dev/null 2>&1; then
                http_proxy= https_proxy= HTTP_PROXY= HTTPS_PROXY= ALL_PROXY= all_proxy= \
                    wget -q -O "$_fm_tmp" -T "$_fm_t" "$_fm_url" || _fm_rc=$?
            else printf '%s\n' "fetch: curl or wget is required" >&2; _fm_rc=127; fi
            ;;
        proxy)
            if ! command -v curl >/dev/null 2>&1; then
                printf '%s\n' "fetch: proxy probe requires curl" >&2; _fm_rc=127
            elif [ -n "$_fm_a" ]; then
                curl -fLSs --proxy "$_fm_p" --proxy-user "$_fm_a" --connect-timeout "$_fm_t" --max-time "$_fm_t" -o "$_fm_tmp" "$_fm_url" || _fm_rc=$?
            else
                curl -fLSs --proxy "$_fm_p" --connect-timeout "$_fm_t" --max-time "$_fm_t" -o "$_fm_tmp" "$_fm_url" || _fm_rc=$?
            fi
            ;;
        *) printf '%s\n' "fetch: unknown HTTP mode: $_fm_mode" >&2; _fm_rc=2 ;;
    esac
    if [ "$_fm_rc" -ne 0 ] || [ ! -s "$_fm_tmp" ] || ! mv -f "$_fm_tmp" "$_fm_out"; then
        rm -f "$_fm_tmp"
        [ "$_fm_rc" -ne 0 ] && return "$_fm_rc" || return 1
    fi
}

fetch_http_direct() {
    [ -n "${1:-}" ] && [ -n "${2:-}" ] || { printf '%s\n' "fetch_http_direct: usage: fetch_http_direct URL OUTPUT [TIMEOUT]" >&2; return 2; }
    _fetch_t=$(_fetch_timeout_secs "${3:-}") || return $?
    _fetch_mode_run direct "$1" "$2" "$_fetch_t"
}

fetch_http_proxy() {
    [ -n "${1:-}" ] && [ -n "${2:-}" ] && [ -n "${3:-}" ] || { printf '%s\n' "fetch_http_proxy: usage: fetch_http_proxy URL OUTPUT PROXY [TIMEOUT] [AUTH]" >&2; return 2; }
    _fetch_t=$(_fetch_timeout_secs "${4:-}") || return $?
    _fetch_mode_run proxy "$1" "$2" "$_fetch_t" "$3" "${5:-}"
}

fetch_http() {
    _fh_u=${1:-}; _fh_o=${2:-}
    [ -n "$_fh_u" ] && [ -n "$_fh_o" ] || { printf '%s\n' "fetch_http: usage: fetch_http URL OUTPUT [TIMEOUT [HTTPS_ONLY [MAX_BYTES]]]" >&2; return 2; }
    _fh_t=$(_fetch_timeout_secs "${3:-}") || return $?
    _fh_h=${4:-0}; _fh_m=${5:-}
    case $_fh_h in 0|1) ;; *) printf '%s\n' "fetch_http: HTTPS-only mode must be 0 or 1" >&2; return 2 ;; esac
    if [ "$_fh_h" = 1 ]; then
        case $_fh_m in ''|*[!0-9]*|0) printf '%s\n' "fetch_http: secure fetch requires a positive byte limit" >&2; return 2 ;; esac
    fi
    _fh_tmp=$(file_mktemp "$(dirname "$_fh_o")") || return 1
    _fh_rc=0
    if command -v curl >/dev/null 2>&1; then _fetch_http_curl "$_fh_u" "$_fh_tmp" "$_fh_t" "$_fh_h" "$_fh_m" || _fh_rc=$?
    elif command -v wget >/dev/null 2>&1; then _fetch_http_wget "$_fh_u" "$_fh_tmp" "$_fh_t" "$_fh_h" || _fh_rc=$?
    else rm -f "$_fh_tmp"; printf '%s\n' "fetch_http: curl or wget is required" >&2; return 127; fi
    if [ "$_fh_rc" -ne 0 ]; then rm -f "$_fh_tmp"; printf '%s\n' "fetch_http: download failed: $_fh_u" >&2; return "$_fh_rc"; fi
    if [ ! -s "$_fh_tmp" ]; then rm -f "$_fh_tmp"; printf '%s\n' "fetch_http: empty response: $_fh_u" >&2; return 1; fi
    mv -f "$_fh_tmp" "$_fh_o" || { rm -f "$_fh_tmp"; return 1; }
}

fetch_to_temp() {
    [ -n "${1:-}" ] || { printf '%s\n' "fetch_to_temp: missing URL" >&2; return 2; }
    _ft_tmp=$(file_mktemp) || return 1
    fetch_http "$1" "$_ft_tmp" "${2:-}" && { printf '%s\n' "$_ft_tmp"; return 0; }
    rm -f "$_ft_tmp"; return 1
}

fetch_atomic() {
    _fa_u=${1:-}; _fa_d=${2:-}; _fa_v=${3:-}
    [ -n "$_fa_u" ] && [ -n "$_fa_d" ] || { printf '%s\n' "fetch_atomic: usage: fetch_atomic URL DEST [VALIDATOR [TIMEOUT [MAX_BYTES [HTTPS_ONLY]]]]" >&2; return 2; }
    _fa_dir=$(dirname "$_fa_d")
    [ -d "$_fa_dir" ] || { printf '%s\n' "fetch_atomic: destination directory missing: $_fa_dir" >&2; return 1; }
    _fa_tmp=$(file_mktemp "$_fa_dir") || return 1
    if ! fetch_http "$_fa_u" "$_fa_tmp" "${4:-}" "${6:-0}" "${5:-}"; then rm -f "$_fa_tmp"; return 1; fi
    if [ -n "$_fa_v" ] && ! "$_fa_v" "$_fa_tmp"; then rm -f "$_fa_tmp"; printf '%s\n' "fetch_atomic: validation failed" >&2; return 1; fi
    file_atomic_replace "$_fa_d" "$_fa_tmp" || { rm -f "$_fa_tmp"; return 1; }
    rm -f "$_fa_tmp"
}
