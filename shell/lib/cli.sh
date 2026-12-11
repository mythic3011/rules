#!/bin/sh
# POSIX CLI helpers for TTY, color, and confirmation.
# Prefix: cli_
set -eu

cli_is_tty() { [ -t 1 ]; }
cli_tty_path() { printf '%s\n' "${CLI_TTY_PATH:-/dev/tty}"; }
cli_color_enabled() { [ -z "${NO_COLOR:-}" ] && [ -t 1 ]; }
_cli_color_on_fd() { [ -z "${NO_COLOR:-}" ] && [ -t "$1" ]; }

cli_has_controlling_tty() {
    _cli_p=$(cli_tty_path)
    (exec 9<>"$_cli_p") 2>/dev/null && return 0
    [ -t 0 ]
}

cli_read_tty() {
    _cli_p=$(cli_tty_path)
    if (exec 9<>"$_cli_p") 2>/dev/null; then
        IFS= read -r _cli_v < "$_cli_p" || return 1
    else
        IFS= read -r _cli_v || return 1
    fi
    printf '%s\n' "$_cli_v"
}

cli_set_assume_yes() {
    case ${1:-1} in
        0|false|FALSE|False|no|NO|off|OFF|n|N) _CLI_ASSUME_YES=0 ;;
        *) _CLI_ASSUME_YES=1 ;;
    esac
}

_cli_emit() {
    _cli_fd=$1; _cli_col=$2; _cli_tag=$3; shift 3
    if _cli_color_on_fd "$_cli_fd"; then _cli_fmt="\033[${_cli_col}m${_cli_tag}\033[0m %s\n"
    else _cli_fmt="${_cli_tag} %s\n"; fi
    if [ "$_cli_fd" -eq 2 ]; then printf "$_cli_fmt" "$*" >&2
    else printf "$_cli_fmt" "$*"; fi
}

cli_info() { _cli_emit 1 36 "info:" "$*"; }
cli_warn() { _cli_emit 2 33 "warn:" "$*"; }
cli_error() { _cli_emit 2 31 "error:" "$*"; }
cli_success() { _cli_emit 1 32 "ok:" "$*"; }
cli_kv() { _cli_k=$1; shift; printf '%s: %s\n' "$_cli_k" "$*"; }
cli_step() { printf '[%s/%s] %s\n' "$1" "$2" "$3"; }

cli_section() {
    if _cli_color_on_fd 1; then printf '\033[1m== %s ==\033[0m\n' "$*"
    else printf '== %s ==\n' "$*"; fi
}

cli_table() {
    awk -F '\t' '{
        if (NF > nf) nf = NF
        for (i = 1; i <= NF; i++) {
            cell[NR, i] = $i
            if (length($i) > w[i]) w[i] = length($i)
        }
        rows = NR
    } END {
        for (r = 1; r <= rows; r++) {
            for (i = 1; i <= nf; i++) printf "%-*s%s", w[i], cell[r, i], (i < nf ? "  " : "\n")
        }
    }'
}

cli_confirm() {
    case ${_CLI_ASSUME_YES:-${CLI_ASSUME_YES:-0}} in
        1|true|TRUE|True|yes|YES|on|ON|y|Y) return 0 ;;
    esac
    cli_has_controlling_tty || return 1
    printf '%s [y/N] ' "${1:-Continue?}" >&2
    _cli_ans=$(cli_read_tty) || return 1
    case $_cli_ans in y|Y|yes|YES|Yes) return 0 ;; *) return 1 ;; esac
}

cli_die() {
    _cli_code=1; _cli_msg=$*
    case ${2:-} in
        [0-9]|[1-9][0-9]|[1-9][0-9][0-9]) _cli_msg=$1; _cli_code=$2 ;;
    esac
    [ -n "$_cli_msg" ] || _cli_msg="aborted"
    cli_error "$_cli_msg"
    exit "$_cli_code"
}
