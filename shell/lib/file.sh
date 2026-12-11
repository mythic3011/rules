#!/bin/sh
# File helpers: temp files/dirs, checksums, atomic replace.
# Prefix: file_
set -eu

_file_mk_fallback() {
    _fmf_kind=$1; _fmf_dir=$2; _fmf_i=0
    while [ "$_fmf_i" -lt 100 ]; do
        _fmf_p="$_fmf_dir/shlib.${_fmf_kind}.$$.$_fmf_i"
        if [ "$_fmf_kind" = d ]; then
            (umask 077; mkdir "$_fmf_p") 2>/dev/null && { printf '%s\n' "$_fmf_p"; return 0; }
        else
            (umask 077; set -C; : > "$_fmf_p") 2>/dev/null && { printf '%s\n' "$_fmf_p"; return 0; }
        fi
        _fmf_i=$((_fmf_i + 1))
    done
    return 1
}

file_mktemp() {
    _file_d=${1:-${TMPDIR:-/tmp}}
    [ -d "$_file_d" ] || { printf '%s\n' "file_mktemp: not a directory: $_file_d" >&2; return 1; }
    if command -v mktemp >/dev/null 2>&1; then mktemp "$_file_d/shlib.XXXXXX"
    else _file_mk_fallback f "$_file_d" || { printf '%s\n' "file_mktemp: unable to create temp file" >&2; return 1; }; fi
}

file_mktemp_dir() {
    _file_d=${1:-${TMPDIR:-/tmp}}
    [ -d "$_file_d" ] || { printf '%s\n' "file_mktemp_dir: not a directory: $_file_d" >&2; return 1; }
    if command -v mktemp >/dev/null 2>&1; then
        _file_out=$(mktemp -d "$_file_d/shlib.d.XXXXXX") || return 1
        chmod 0700 "$_file_out" 2>/dev/null || true
        printf '%s\n' "$_file_out"
    else
        _file_mk_fallback d "$_file_d" || { printf '%s\n' "file_mktemp_dir: unable to create temp dir" >&2; return 1; }
    fi
}

_file_sha256_run() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$@" | awk '{print $1}'
    elif command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 "$@" | awk '{print $NF}'
    else printf '%s\n' "file_sha256: no sha256 tool found" >&2; return 127; fi
}

file_sha256() {
    [ -n "${1:-}" ] && [ -f "$1" ] || { printf '%s\n' "file_sha256: not a file: ${1:-}" >&2; return 1; }
    _file_sha256_run "$1"
}

file_sha256_stdin() {
    _file_sha256_run
}

file_atomic_replace() {
    _file_ar_t=${1:-}; _file_ar_s=${2:-}; _file_ar_m=${3:-}
    [ -n "$_file_ar_t" ] && [ -n "$_file_ar_s" ] || {
        printf '%s\n' "file_atomic_replace: usage: file_atomic_replace TARGET SOURCE [MODE]" >&2; return 2
    }
    [ -f "$_file_ar_s" ] || { printf '%s\n' "file_atomic_replace: source not a file: $_file_ar_s" >&2; return 1; }
    _file_ar_dir=$(dirname "$_file_ar_t")
    [ -d "$_file_ar_dir" ] || { printf '%s\n' "file_atomic_replace: destination directory missing: $_file_ar_dir" >&2; return 1; }
    _file_ar_tmp=$(file_mktemp "$_file_ar_dir") || return 1
    if ! cp "$_file_ar_s" "$_file_ar_tmp" || { [ -n "$_file_ar_m" ] && ! chmod "$_file_ar_m" "$_file_ar_tmp"; } || ! mv -f "$_file_ar_tmp" "$_file_ar_t"; then
        rm -f "$_file_ar_tmp"
        return 1
    fi
}
