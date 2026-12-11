#!/bin/sh
# nftables helpers that only touch objects owned by a caller-supplied prefix.
# Prefix: nft_
set -eu

_nft_require() {
    command -v nft >/dev/null 2>&1 && return 0
    printf '%s\n' "nft: command not found" >&2; return 127
}

_nft_require_prefix() {
    [ -n "${1:-}" ] && return 0
    printf '%s\n' "nft: refusing empty ownership prefix" >&2; return 2
}

_nft_scan_awk() {
    NFT_MODE=$1 NFT_PREFIX=${2:-} awk '
        BEGIN { mode = ENVIRON["NFT_MODE"]; prefix = ENVIRON["NFT_PREFIX"] }
        mode == "dump" && $1 == "set" {
            name = $2; gsub(/\{/, "", name)
            if (name != "" && index(name, prefix) == 1) sets[++nsets] = name
        }
        {
            c = ""; h = ""
            if (match($0, /comment "[^"]*"/)) c = substr($0, RSTART + 9, RLENGTH - 10)
            if (match($0, /# handle [0-9]+/)) { h = substr($0, RSTART + 9); gsub(/[^0-9].*/, "", h) }
            else if (match($0, /handle [0-9]+/)) { h = substr($0, RSTART + 7); gsub(/[^0-9].*/, "", h) }
            if (c != "" && h != "" && (prefix == "" || index(c, prefix) == 1)) {
                if (mode == "handles") print h
                else if (mode == "dump") print "rule\t" h "\t" c
            }
        }
        END { if (mode == "dump") for (i = 1; i <= nsets; i++) print "set\t" sets[i] }
    '
}

nft_table_exists() { _nft_require && nft list table "$1" "$2" >/dev/null 2>&1; }
nft_chain_exists() { _nft_require && nft list chain "$1" "$2" "$3" >/dev/null 2>&1; }
nft_set_exists() { _nft_require && nft list set "$1" "$2" "$3" >/dev/null 2>&1; }
nft_list_chain() { _nft_require && nft -a list chain "$1" "$2" "$3"; }
nft_list_table() { _nft_require && nft -a list table "$1" "$2"; }
nft_delete_table() { _nft_require && nft delete table "$1" "$2"; }
nft_delete_chain() { _nft_require && nft flush chain "$1" "$2" "$3" && nft delete chain "$1" "$2" "$3"; }

nft_rule_handles_by_comment() {
    _nft_require || return $?; _nft_require_prefix "${4:-}" || return $?
    nft -a list chain "$1" "$2" "$3" 2>/dev/null | _nft_scan_awk handles "$4"
}

nft_delete_rules_by_comment() {
    _nft_require || return $?; _nft_require_prefix "${4:-}" || return $?
    _nft_handles=$(nft_rule_handles_by_comment "$1" "$2" "$3" "$4") || return $?
    [ -n "$_nft_handles" ] || return 0
    _nft_rev=
    for _nft_h in $_nft_handles; do _nft_rev="$_nft_h $_nft_rev"; done
    { for _nft_h in $_nft_rev; do [ -n "$_nft_h" ] && printf 'delete rule %s %s %s handle %s\n' "$1" "$2" "$3" "$_nft_h"; done; } | nft -f -
}

nft_delete_owned_set() {
    _nft_require || return $?; _nft_require_prefix "${4:-}" || return $?
    case $3 in "$4"*) ;; *) printf '%s\n' "nft: refusing to delete unowned set: $3" >&2; return 2 ;; esac
    nft_set_exists "$1" "$2" "$3" || return 0
    nft delete set "$1" "$2" "$3"
}

nft_apply_batch() {
    _nft_require || return $?
    [ -n "${1:-}" ] || { printf '%s\n' "nft_apply_batch: missing batch file" >&2; return 2; }
    [ "$1" = "-" ] && { nft -f -; return $?; }
    [ -f "$1" ] || { printf '%s\n' "nft_apply_batch: not a file: $1" >&2; return 1; }
    nft -f "$1"
}

nft_dump_owned_state() {
    _nft_require || return $?; _nft_require_prefix "${3:-}" || return $?
    nft -a list table "$1" "$2" 2>/dev/null | _nft_scan_awk dump "$3"
}
