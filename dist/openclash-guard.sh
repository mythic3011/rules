#!/bin/sh
set -eu

# GENERATED FILE — DO NOT EDIT
# App: openclash-guard
# Manifest: shell/manifest.json

# BEGIN MODULE: cli
# POSIX CLI helpers for TTY, color, and confirmation.
# Prefix: cli_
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
# END MODULE: cli

# BEGIN MODULE: env
# Generic environment helpers (bool/int/default).
# Prefix: env_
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
# END MODULE: env

# BEGIN MODULE: file
# File helpers: temp files/dirs, checksums, atomic replace.
# Prefix: file_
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
# END MODULE: file

# BEGIN MODULE: fetch
# HTTP fetch with temp + optional validate + atomic replace.
# Prefix: fetch_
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
# END MODULE: fetch

# BEGIN MODULE: guard-overlay
# Guard-owned OpenClash custom-overwrite integration for staged rule providers.
# Prefix: guard_overlay_
_GUARD_OVERLAY_BEGIN="# BEGIN openclash-guard rules"
_GUARD_OVERLAY_END="# END openclash-guard rules"
_GUARD_OVERLAY_RUNTIME_BIN=${GUARD_OVERLAY_RUNTIME_BIN:-/usr/bin/openclash-guard}

guard_overlay_provider_specs() {
    printf '%s\n' \
        "Custom_Direct_Domain domain Custom_Direct_Domain.yaml" \
        "Custom_Direct_Classical_IP classical Custom_Direct_Classical_IP.yaml" \
        "Custom_Proxy_Domain domain Custom_Proxy_Domain.yaml" \
        "Custom_Proxy_Classical_IP classical Custom_Proxy_Classical_IP.yaml"
}

_guard_overlay_hook_path() { printf '%s\n' "${GUARD_OPENCLASH_CUSTOM_OVERWRITE:-${GUARD_PREFIX:-}/etc/openclash/custom/openclash_custom_overwrite.sh}"; }
_guard_overlay_backup_path() { printf '%s\n' "${GUARD_OVERLAY_BACKUP_FILE:-${GUARD_PREFIX:-}/etc/openclash-guard/backups/openclash_custom_overwrite.sh}"; }
_guard_overlay_provider_root() { printf '%s/providers\n' "${GUARD_RULES_DIR:-${GUARD_PREFIX:-}/etc/openclash-guard/rules}"; }

_guard_overlay_validate_hook() {
    _gov=$1
    [ -f "$_gov" ] && [ ! -L "$_gov" ] || { cli_error "OpenClash custom-overwrite hook is missing or not a regular file: $_gov"; return 1; }
    /bin/sh -n "$_gov" || { cli_error "OpenClash custom-overwrite hook has invalid shell syntax: $_gov"; return 1; }
    grep -E '^[[:space:]]*CONFIG_FILE=.*\$1' "$_gov" >/dev/null 2>&1 || {
        cli_error "OpenClash custom-overwrite hook does not expose CONFIG_FILE from its first argument"; return 1
    }
    _gov_rc=0
    _GOB=$_GUARD_OVERLAY_BEGIN _GOE=$_GUARD_OVERLAY_END awk '
        BEGIN { b=ENVIRON["_GOB"]; e=ENVIRON["_GOE"] }
        $0 == b { bc++ } $0 == e { ec++ } /^[[:space:]]*exit[[:space:]]+0[[:space:]]*$/ { xc++ }
        END {
            if ((bc != 0 || ec != 0) && (bc != 1 || ec != 1)) exit 11
            if (xc != 1) exit 12
        }
    ' "$_gov" || _gov_rc=$?
    [ "$_gov_rc" -eq 0 ] && return 0
    [ "$_gov_rc" -eq 11 ] && cli_error "OpenClash custom-overwrite hook has unexpected Guard marker shape" || \
        cli_error "OpenClash custom-overwrite hook must contain exactly one terminal 'exit 0'"
    return 1
}

_guard_overlay_strip_block() {
    _GOB=$_GUARD_OVERLAY_BEGIN _GOE=$_GUARD_OVERLAY_END awk '
        BEGIN { b=ENVIRON["_GOB"]; e=ENVIRON["_GOE"] }
        $0 == b { if (inb) exit 2; inb = 1; next }
        $0 == e { if (!inb) exit 2; inb = 0; next }
        !inb { print }
        END { if (inb) exit 2 }
    ' "$1" > "$2"
}

guard_overlay_is_active() {
    _goia=$(_guard_overlay_hook_path)
    [ -f "$_goia" ] || return 1
    _GOB=$_GUARD_OVERLAY_BEGIN _GOE=$_GUARD_OVERLAY_END awk '
        $0 == ENVIRON["_GOB"] { b++ } $0 == ENVIRON["_GOE"] { e++ } END { exit !(b == 1 && e == 1) }
    ' "$_goia"
}

guard_overlay_activation() { guard_overlay_is_active && printf 'active\n' || printf 'staged\n'; }

guard_overlay_activate() {
    while [ "$#" -gt 0 ]; do
        case $1 in --yes|-y) cli_set_assume_yes 1; shift ;; *) cli_error "unknown rules activate option: $1"; return 2 ;; esac
    done
    _goa_h=$(_guard_overlay_hook_path); _guard_overlay_validate_hook "$_goa_h" || return $?
    cli_confirm "Install the marked OpenClash Guard rule-provider overlay?" || { cli_error "refusing to activate staged rules without confirmation (pass --yes)"; return 1; }
    _goa_d=$(dirname "$_goa_h")
    _goa_s=$(file_mktemp "$_goa_d") && _goa_c=$(file_mktemp "$_goa_d") || { rm -f "${_goa_s:-}" "${_goa_c:-}"; return 1; }
    _goa_blk=$(printf '%s\nif [ ! -x "%s" ]; then\n    printf '\''%%s\\n'\'' "openclash-guard: rules overlay runtime is missing" >&2\n    exit 1\nfi\n"%s" rules apply-overlay "${CONFIG_FILE:-}" || exit $?\n%s' \
        "$_GUARD_OVERLAY_BEGIN" "$_GUARD_OVERLAY_RUNTIME_BIN" "$_GUARD_OVERLAY_RUNTIME_BIN" "$_GUARD_OVERLAY_END")
    if ! _guard_overlay_strip_block "$_goa_h" "$_goa_s" || \
       ! _GO_BLK=$_goa_blk awk '
            /^[[:space:]]*exit[[:space:]]+0[[:space:]]*$/ && !ins { print ENVIRON["_GO_BLK"]; ins = 1 }
            { print }
            END { if (!ins) exit 3 }
        ' "$_goa_s" > "$_goa_c" || \
       ! /bin/sh -n "$_goa_c" || \
       ! _GOB=$_GUARD_OVERLAY_BEGIN _GOE=$_GUARD_OVERLAY_END awk '$0==ENVIRON["_GOB"]{b++}$0==ENVIRON["_GOE"]{e++}END{exit !(b==1&&e==1)}' "$_goa_c"; then
        rm -f "$_goa_s" "$_goa_c"; cli_error "unable to construct a valid OpenClash custom-overwrite hook; keeping last-good"; return 1
    fi
    _goa_bak=$(_guard_overlay_backup_path)
    if [ ! -e "$_goa_bak" ]; then
        mkdir -p "$(dirname "$_goa_bak")"
        cp -p "$_goa_h" "$_goa_bak" || { rm -f "$_goa_s" "$_goa_c"; cli_error "unable to back up OpenClash custom-overwrite hook"; return 1; }
    fi
    if ! cmp -s "$_goa_h" "$_goa_c" && ! file_atomic_replace "$_goa_h" "$_goa_c"; then
        rm -f "$_goa_s" "$_goa_c"; cli_error "unable to publish OpenClash custom-overwrite hook; keeping last-good"; return 1
    fi
    rm -f "$_goa_s" "$_goa_c"
    cli_success "rule-provider overlay activated; restart OpenClash to apply it"
}

guard_overlay_deactivate() {
    while [ "$#" -gt 0 ]; do
        case $1 in --yes|-y) cli_set_assume_yes 1; shift ;; *) cli_error "unknown rules deactivate option: $1"; return 2 ;; esac
    done
    _god_h=$(_guard_overlay_hook_path)
    [ -f "$_god_h" ] || { cli_info "rule-provider overlay is not installed"; return 0; }
    _guard_overlay_validate_hook "$_god_h" || return $?
    guard_overlay_is_active || { cli_info "rule-provider overlay is not installed"; return 0; }
    cli_confirm "Remove only the marked OpenClash Guard rule-provider overlay?" || { cli_error "refusing to deactivate rules without confirmation (pass --yes)"; return 1; }
    _god_c=$(file_mktemp "$(dirname "$_god_h")") || return 1
    if ! _guard_overlay_strip_block "$_god_h" "$_god_c" || ! /bin/sh -n "$_god_c"; then
        rm -f "$_god_c"; cli_error "unable to remove the marked overlay safely; keeping last-good"; return 1
    fi
    file_atomic_replace "$_god_h" "$_god_c" || { rm -f "$_god_c"; cli_error "unable to publish OpenClash custom-overwrite hook; keeping last-good"; return 1; }
    rm -f "$_god_c" "$(_guard_overlay_backup_path)"
    cli_success "removed only the marked rule-provider overlay; staged rule data was preserved"
}

guard_overlay_apply_config() {
    _gac_cfg=${1:-}
    [ -n "$_gac_cfg" ] && [ -f "$_gac_cfg" ] && [ ! -L "$_gac_cfg" ] || { cli_error "rules apply-overlay requires a regular active config file"; return 2; }
    command -v ruby >/dev/null 2>&1 || { cli_error "OpenClash Ruby runtime is required for structured provider replacement"; return 127; }
    _gac_r=${_GUARD_OVERLAY_PROVIDER_ROOT:-$(_guard_overlay_provider_root)}
    while IFS=' ' read -r _gn _gb _gf; do
        [ -n "$_gn" ] || continue
        _gp="$_gac_r/$_gf"
        [ -s "$_gp" ] && awk 'NR==1{ok=($0=="payload:")}END{exit(ok?0:1)}' "$_gp" || { cli_error "staged provider is missing or invalid: $_gp"; return 1; }
    done <<EOF
$(guard_overlay_provider_specs)
EOF
    _gac_tmp=$(file_mktemp "$(dirname "$_gac_cfg")") || return 1
    set -- "$_gac_cfg" "$_gac_tmp" "$_gac_r"
    while IFS=' ' read -r _gn _gb _gf; do [ -n "$_gn" ] && set -- "$@" "$_gn" "$_gb" "$_gf"; done <<EOF
$(guard_overlay_provider_specs)
EOF
    if ! ruby -ryaml -e '
def safe_yaml(t); YAML.safe_load(t, permitted_classes: [], permitted_symbols: [], aliases: true); rescue ArgumentError; YAML.safe_load(t, [], [], true); end
args = ARGV.dup; src, out, root = args.shift(3)
abort("invalid provider specification") unless args.length == 12
doc = safe_yaml(File.binread(src)); abort("active config root must be a mapping") unless doc.is_a?(Hash)
prov = doc["rule-providers"]; abort("active config rule-providers must be a mapping") unless prov.is_a?(Hash)
specs = {}; args.each_slice(3) { |n, b, f| specs[n] = [b, f] }
miss = specs.keys.reject { |k| prov.key?(k) }; abort("reserved providers missing: #{miss.join(",")}") unless miss.empty?
specs.each { |k, (b, f)| prov[k] = {"type"=>"file", "behavior"=>b, "format"=>"yaml", "path"=>File.join(root, f)} }
ren = YAML.dump(doc); chk = safe_yaml(ren); abort("rendered config root must be a mapping") unless chk.is_a?(Hash)
op = chk["rule-providers"]; abort("rendered providers missing") unless op.is_a?(Hash)
specs.each { |k, (b, f)| abort("rendered provider mismatch: #{k}") unless op[k] == {"type"=>"file","behavior"=>b,"format"=>"yaml","path"=>File.join(root, f)} }
File.binwrite(out, ren)
' "$@"; then
        rm -f "$_gac_tmp"; cli_error "active config lacks the expected four provider slots; leaving it untouched"; return 1
    fi
    file_atomic_replace "$_gac_cfg" "$_gac_tmp" || { rm -f "$_gac_tmp"; cli_error "unable to publish validated active config; keeping last-good"; return 1; }
    rm -f "$_gac_tmp"
}
# END MODULE: guard-overlay

# BEGIN MODULE: json
# Restricted JSON get/keys/list + zero-fork string escape.
# Prefix: json_
_JSON_FLAT_PATH=
_JSON_FLAT_DATA=
_JSON_FLAT_PATH2=
_JSON_FLAT_DATA2=
_JSON_LF='
'
_JSON_CR=$(printf '\r')
_JSON_TAB=$(printf '\t')

_json_normalize_path() {
    _json_np=${1:-}
    case $_json_np in
        \$.*) _json_np=${_json_np#\$.} ;;
        @.*) _json_np=${_json_np#@.} ;;
        .*) _json_np=${_json_np#.} ;;
    esac
    case $_json_np in *\[[0-9]*\]*)
        _json_np_out=
        while :; do
            case $_json_np in
                *\[[0-9]*\]*)
                    _json_np_h=${_json_np%%\[[0-9]*\]*}
                    _json_np_t=${_json_np#*"$_json_np_h["}
                    _json_np_i=${_json_np_t%%\]*}
                    _json_np=${_json_np_t#*\]}
                    case $_json_np_i in
                        ''|*[!0-9]*) _json_np_out="${_json_np_out}${_json_np_h}[${_json_np_i}]" ;;
                        *) _json_np_out="${_json_np_out}${_json_np_h}.${_json_np_i}" ;;
                    esac
                    ;;
                *) _json_np="${_json_np_out}${_json_np}"; break ;;
            esac
        done
    ;; esac
    printf '%s\n' "$_json_np"
}

_json_require_file() {
    [ -n "${1:-}" ] && [ -f "$1" ] && return 0
    printf '%s\n' "json: not a file: ${1:-}" >&2
    return 1
}

_json_flatten_awk() {
    awk '
        { chunks[++nchunks] = $0 "\n" }
        function join_chunks(    c, nc, i) {
            if (!nchunks) return ""
            c = nchunks
            while (c > 1) {
                nc = 0
                for (i = 1; i <= c; i += 2) chunks[++nc] = (i < c) ? chunks[i] chunks[i + 1] : chunks[i]
                c = nc
            }
            return chunks[1]
        }
        function peek() { return substr(src, pos, 1) }
        function skip(    c) {
            while (pos <= n && ((c = substr(src, pos, 1)) == " " || c == "\t" || c == "\n" || c == "\r")) pos++
        }
        function fail(msg) { printf "json: %s\n", msg > "/dev/stderr"; exit 2 }
        function emit(p, v) {
            if (p ~ /[[:cntrl:]]/ || v ~ /[[:cntrl:]]/) fail("control characters are unsupported")
            if (p != "") print p "\t" v
        }
        function parse_string(    c, out, s, hex) {
            if (peek() != "\"") fail("expected string")
            pos++; out = ""; s = pos
            while (pos <= n) {
                c = substr(src, pos, 1)
                if (c == "\"") { if (pos > s) out = out substr(src, s, pos - s); pos++; return out }
                if (c == "\\") {
                    if (pos > s) out = out substr(src, s, pos - s)
                    pos++
                    if (pos > n) fail("unterminated string")
                    c = substr(src, pos, 1); pos++
                    if (c == "n") out = out "\n"; else if (c == "t") out = out "\t"
                    else if (c == "r") out = out "\r"; else if (c == "b") out = out "\b"
                    else if (c == "f") out = out "\f"
                    else if (c == "u") {
                        hex = substr(src, pos, 4)
                        if (hex !~ /^[0-9A-Fa-f]{4}$/) fail("invalid unicode escape")
                        if (tolower(hex) ~ /^00([01][0-9a-f]|7f|[89][0-9a-f])$/) fail("control characters are unsupported")
                        out = out "\\u" hex; pos += 4
                    } else out = out c
                    s = pos; continue
                }
                if (c ~ /[[:cntrl:]]/) fail("unescaped control character in string")
                pos++
            }
            fail("unterminated string")
        }
        function parse_literal(    s, raw) {
            s = pos
            while (pos <= n && substr(src, pos, 1) ~ /[0-9A-Za-z.+-]/) pos++
            raw = substr(src, s, pos - s)
            if (raw == "") fail("expected value")
            return raw
        }
        function parse_object(p,    k, c) {
            if (peek() != "{") fail("expected object")
            pos++; skip()
            if (peek() == "}") { pos++; if (p != "") emit(p, "{}"); return }
            while (pos <= n) {
                skip(); k = parse_string(); skip()
                if (peek() != ":") fail("expected colon")
                pos++; skip()
                parse_value((p == "" ? k : p "." k)); skip(); c = peek()
                if (c == ",") { pos++; continue }
                if (c == "}") { pos++; return }
                fail("expected comma or }")
            }
            fail("unterminated object")
        }
        function parse_array(p,    i, c) {
            if (peek() != "[") fail("expected array")
            pos++; skip(); i = 0
            if (peek() == "]") { pos++; if (p != "") emit(p, "[]"); return }
            while (pos <= n) {
                skip(); parse_value(p "." i); i++; skip(); c = peek()
                if (c == ",") { pos++; continue }
                if (c == "]") { pos++; return }
                fail("expected comma or ]")
            }
            fail("unterminated array")
        }
        function parse_value(p,    c) {
            skip(); c = peek()
            if (c == "{") parse_object(p)
            else if (c == "[") parse_array(p)
            else if (c == "\"") emit(p, parse_string())
            else emit(p, parse_literal())
        }
        END {
            src = join_chunks(); n = length(src); pos = 1; skip()
            if (pos > n) fail("empty JSON")
            parse_value(""); skip()
            if (pos <= n && peek() != "") fail("trailing JSON content")
        }
    ' "$1"
}

json_cache_clear() {
    _JSON_FLAT_PATH=
    _JSON_FLAT_DATA=
    _JSON_FLAT_PATH2=
    _JSON_FLAT_DATA2=
}

json_load() {
    _json_require_file "${1:-}" || return $?
    [ "$1" = "$_JSON_FLAT_PATH" ] && [ -n "$_JSON_FLAT_DATA" ] && return 0
    if [ "$1" = "$_JSON_FLAT_PATH2" ] && [ -n "$_JSON_FLAT_DATA2" ]; then
        _json_t=$_JSON_FLAT_PATH; _JSON_FLAT_PATH=$_JSON_FLAT_PATH2; _JSON_FLAT_PATH2=$_json_t
        _json_t=$_JSON_FLAT_DATA; _JSON_FLAT_DATA=$_JSON_FLAT_DATA2; _JSON_FLAT_DATA2=$_json_t
        return 0
    fi
    _json_new=$(_json_flatten_awk "$1") || { _JSON_FLAT_PATH=; _JSON_FLAT_DATA=; return 1; }
    if [ -n "$_JSON_FLAT_PATH" ] && [ -n "$_JSON_FLAT_DATA" ]; then
        _JSON_FLAT_PATH2=$_JSON_FLAT_PATH; _JSON_FLAT_DATA2=$_JSON_FLAT_DATA
    fi
    _JSON_FLAT_PATH=$1; _JSON_FLAT_DATA=$_json_new
}

json_escape() {
    _json_es=${1-}
    case $_json_es in
        *[!A-Za-z0-9_./:@+=,-]*) ;;
        *) printf '"%s"' "$_json_es"; return 0 ;;
    esac
    printf '%s\n' "$_json_es" | awk '
        { gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); gsub(/\r/, "\\r"); gsub(/\t/, "\\t")
          s = (NR > 1 ? s "\\n" : "") $0 }
        END { printf "\"%s\"", s }
    '
}

json_get() {
    _json_jg_file=${1:-}; _json_jg_path=${2:-}
    _json_require_file "$_json_jg_file" || return $?
    [ -n "$_json_jg_path" ] || { printf '%s\n' "json_get: missing path" >&2; return 2; }
    _json_jg_path=$(_json_normalize_path "$_json_jg_path")
    if [ -z "${JSON_FORCE_AWK:-}" ] && command -v jsonfilter >/dev/null 2>&1; then
        case $_json_jg_path in ''|.*|*[!A-Za-z0-9._]*) ;; *)
            _json_jg_out=$(jsonfilter -i "$_json_jg_file" -e "@.$_json_jg_path" 2>/dev/null) || _json_jg_out=
            if [ -n "$_json_jg_out" ]; then
                case $_json_jg_out in
                    *"$_JSON_LF"*|*"$_JSON_CR"*|*"$_JSON_TAB"*) printf '%s\n' "json: control characters are unsupported" >&2; return 2 ;;
                esac
                awk 'BEGIN { if (ARGV[1] ~ /[[:cntrl:]]/) exit 2 }' "$_json_jg_out" || {
                    printf '%s\n' "json: control characters are unsupported" >&2; return 2
                }
                printf '%s\n' "$_json_jg_out"
                return 0
            fi
        ;; esac
    fi
    json_load "$_json_jg_file" || return $?
    printf '%s\n' "$_JSON_FLAT_DATA" | awk -F '\t' -v q="$_json_jg_path" '
        $1 == q { sub(/^[^\t]*\t/, ""); print; found = 1; exit 0 }
        END { if (!found) exit 1 }
    '
}

json_has() {
    _json_jh_file=${1:-}; _json_jh_path=${2:-}
    _json_require_file "$_json_jh_file" || return $?
    [ -n "$_json_jh_path" ] || return 2
    _json_jh_path=$(_json_normalize_path "$_json_jh_path")
    json_load "$_json_jh_file" || return $?
    printf '%s\n' "$_JSON_FLAT_DATA" | awk -F '\t' -v q="$_json_jh_path" '
        $1 == q || index($1, q ".") == 1 { found = 1; exit 0 }
        END { if (!found) exit 1 }
    '
}

json_keys() {
    _json_require_file "${1:-}" || return $?
    _json_jk_path=$(_json_normalize_path "${2:-}")
    json_load "$1" || return $?
    printf '%s\n' "$_JSON_FLAT_DATA" | awk -F '\t' -v p="$_json_jk_path" '{
        if (p == "") rest = $1
        else if ($1 != p && index($1, p ".") == 1) rest = substr($1, length(p) + 2)
        else next
        split(rest, parts, ".")
        if (parts[1] != "" && !seen[parts[1]]++) print parts[1]
    }'
}

json_list() {
    _json_jl_file=${1:-}; _json_jl_path=${2:-}
    _json_require_file "$_json_jl_file" || return $?
    [ -n "$_json_jl_path" ] || { printf '%s\n' "json_list: missing path" >&2; return 2; }
    _json_jl_path=$(_json_normalize_path "$_json_jl_path")
    json_load "$_json_jl_file" || return $?
    printf '%s\n' "$_JSON_FLAT_DATA" | awk -F '\t' -v p="$_json_jl_path" '
        $1 == p && $2 == "[]" { empty = 1; next }
        {
            prefix = p "."
            if (index($1, prefix) != 1) next
            rest = substr($1, length(prefix) + 1)
            if (rest ~ /^[0-9]+$/) {
                val = $0; sub(/^[^\t]*\t/, "", val)
                idx = rest + 0; items[idx] = val
                if (idx > max) max = idx
                found = 1
            }
        }
        END {
            if (empty && !found) exit 0
            if (!found) exit 1
            for (i = 0; i <= max; i++) if (i in items) print items[i]
        }
    '
}
# END MODULE: json

# BEGIN MODULE: distribution
# Generated distribution catalog for cold-start runtime policy refresh.
# Prefix: guard_distribution_
# BEGIN GENERATED DISTRIBUTION CATALOG
_GUARD_DISTRIBUTION_RAW_BASE='https://raw.githubusercontent.com/mythic3011/rules/refs/heads/main'
_GUARD_DISTRIBUTION_CDN_BASE='https://cdn.jsdelivr.net/gh/mythic3011/rules@main'
_GUARD_DISTRIBUTION_ARTIFACT='dist/openclash-guard.sh'
_GUARD_DISTRIBUTION_MANIFEST='dist/manifest.json'
_GUARD_DISTRIBUTION_CHECKSUM='dist/openclash-guard.sha256'
_GUARD_DISTRIBUTION_POLICY='cfg/runtime/openclash-guard.json'
_GUARD_DISTRIBUTION_TEMPLATES='cfg/runtime/openclash-guard-templates.json'
_GUARD_DISTRIBUTION_SIGNATURE='dist/openclash-guard.sh.sig'
_GUARD_DISTRIBUTION_PUBLIC_KEY='untrusted comment: rules release signing 2026-11-23
RWQY0Y5Xcgo1nqOGFWAAHLjWO0g/usQsB6rM688U3OwARuDL40183UBF'
# END GENERATED DISTRIBUTION CATALOG

_guard_distribution_base() {
    [ -n "${2:-}" ] && { printf '%s\n' "${2%/}"; return 0; }
    case ${1:-} in
        github-raw|raw) printf '%s\n' "$_GUARD_DISTRIBUTION_RAW_BASE" ;;
        jsdelivr|cdn) printf '%s\n' "$_GUARD_DISTRIBUTION_CDN_BASE" ;;
        *) return 1 ;;
    esac
}

_guard_distribution_url() {
    _gd_b=$(_guard_distribution_base "${1:-}" "${3:-}") || return $?
    printf '%s/%s\n' "$_gd_b" "${2#/}"
}

_guard_distribution_policy_url() { _guard_distribution_url "${1:-}" "$_GUARD_DISTRIBUTION_POLICY" "${2:-}"; }
_guard_distribution_templates_url() { _guard_distribution_url "${1:-}" "$_GUARD_DISTRIBUTION_TEMPLATES" "${2:-}"; }

guard_distribution_validate_bundle() {
    [ -s "${1:-}" ] || return 1
    _gd_shebang=$(printf '%s%s' '#!' '/bin/sh')
    awk -v s="$_gd_shebang" '
        NR == 1 { h1 = ($0 == s) }
        $0 == s { sc++ }
        /^main "\$@"$/ { mc++ }
        /^# GENERATED FILE/ { gf = 1 }
        END { exit !(h1 && sc == 1 && mc == 1 && gf) }
    ' "$1" && /bin/sh -n "$1"
}

guard_distribution_fetch_bundle() {
    _gd_dest=${1:-}; _gd_src=${2:-auto}
    [ -n "$_gd_dest" ] || return 2
    case $_gd_src in
        auto) _gd_sources="github-raw jsdelivr" ;;
        github-raw|raw|jsdelivr|cdn) _gd_sources=$_gd_src ;;
        *) return 2 ;;
    esac
    if ! command -v usign >/dev/null 2>&1; then
        if command -v cli_error >/dev/null 2>&1; then cli_error "usign is required for release verification"
        elif command -v log_error >/dev/null 2>&1; then log_error "usign is required for release verification"
        else printf '%s\n' "error: usign is required for release verification" >&2; fi
        return 1
    fi
    mkdir -p "$(dirname "$_gd_dest")"
    _gd_to=${GUARD_FETCH_TIMEOUT:-30}; _gd_max=${GUARD_MAX_BUNDLE_BYTES:-2097152}
    for _gd_item in $_gd_sources; do
        _gd_a=; _gd_c=; _gd_m=; _gd_s=; _gd_k=
        _gd_a=$(file_mktemp) && _gd_c=$(file_mktemp) && _gd_m=$(file_mktemp) && \
            _gd_s=$(file_mktemp) && _gd_k=$(file_mktemp) || { rm -f "${_gd_a:-}" "${_gd_c:-}" "${_gd_m:-}" "${_gd_s:-}" "${_gd_k:-}"; return 1; }
        printf '%s\n' "$_GUARD_DISTRIBUTION_PUBLIC_KEY" > "$_gd_k"
        _gd_au=$(_guard_distribution_url "$_gd_item" "$_GUARD_DISTRIBUTION_ARTIFACT") && \
            _gd_cu=$(_guard_distribution_url "$_gd_item" "$_GUARD_DISTRIBUTION_CHECKSUM") && \
            _gd_mu=$(_guard_distribution_url "$_gd_item" "$_GUARD_DISTRIBUTION_MANIFEST") || {
                rm -f "$_gd_a" "$_gd_c" "$_gd_m" "$_gd_s" "$_gd_k"; continue
            }
        _gd_su=$(_guard_distribution_url "$_gd_item" "$_GUARD_DISTRIBUTION_SIGNATURE") || {
            rm -f "$_gd_a" "$_gd_c" "$_gd_m" "$_gd_s" "$_gd_k"; return 1
        }
        if fetch_http "$_gd_au" "$_gd_a" "$_gd_to" 1 "$_gd_max" && \
            fetch_http "$_gd_cu" "$_gd_c" "$_gd_to" 1 4096 && \
            fetch_http "$_gd_mu" "$_gd_m" "$_gd_to" 1 65536 && \
            fetch_http "$_gd_su" "$_gd_s" "$_gd_to" 1 4096 && \
            usign -V -q -m "$_gd_a" -p "$_gd_k" -x "$_gd_s"; then
            _gd_exp=$(awk 'NF {print $1; exit}' "$_gd_c")
            _gd_act=$(file_sha256 "$_gd_a") || _gd_act=
            if command -v json_get >/dev/null 2>&1; then _gd_pair=$(json_get "$_gd_m" sha256 2>/dev/null) || _gd_pair=
            else _gd_pair=$(awk '/"sha256"[[:space:]]*:/ { sub(/.*"sha256"[[:space:]]*:[[:space:]]*"/, ""); sub(/".*/, ""); if ($0 ~ /^[0-9a-fA-F]+$/) { print; exit } }' "$_gd_m"); fi
            if [ -n "$_gd_act" ] && [ "$_gd_act" = "$_gd_exp" ] && [ "$_gd_act" = "$_gd_pair" ] && \
                chmod 0755 "$_gd_a" && guard_distribution_validate_bundle "$_gd_a" && \
                file_atomic_replace "$_gd_dest" "$_gd_a" 0755; then
                chmod 0755 "$_gd_dest" 2>/dev/null || true
                rm -f "$_gd_a" "$_gd_c" "$_gd_m" "$_gd_s" "$_gd_k"
                return 0
            fi
        fi
        rm -f "$_gd_a" "$_gd_c" "$_gd_m" "$_gd_s" "$_gd_k"
    done
    return 1
}
# END MODULE: distribution

# BEGIN MODULE: guard-geo
# Geo provider lookup with timeout, fallback, cache, and last-known-good.
# Prefix: guard_geo_
_GUARD_GEO_PROXY_URL=; _GUARD_GEO_PROXY_AUTH=; _GUARD_GEO_ROUTE=; _GUARD_GEO_ROUTE_REASON=

_guard_geo_json_string() {
    case ${1-} in *[!A-Za-z0-9_./:@+=,-]*) ;; *) printf '%s' "${1-}"; return 0 ;; esac
    printf '%s' "$1" | awk 'BEGIN{ORS=""}{gsub(/\\/,"\\\\");gsub(/"/,"\\\"");gsub(/\t/,"\\t");print}'
}

_guard_geo_is_int() { case ${1:-} in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }
_guard_geo_valid_port() { _guard_geo_is_int "${1:-}" && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }

_guard_geo_cache_path() {
    _gd=${GUARD_GEO_CACHE_DIR:-${GUARD_STATE_DIR:-/etc/openclash-guard}/geo}
    case ${1:-} in
        direct) printf '%s/direct.json\n' "$_gd" ;;
        route)
            _gs=$(printf '%s' "${2:-}" | tr -c 'A-Za-z0-9_-' '_')
            [ -n "$_gs" ] && [ "$_gs" != "_" ] || { printf '%s\n' "guard_geo: invalid route id" >&2; return 2; }
            printf '%s/route-%s.json\n' "$_gd" "$_gs"
            ;;
        *) printf '%s\n' "guard_geo: unknown cache kind: ${1:-}" >&2; return 2 ;;
    esac
}

_guard_geo_uci_get() {
    if command -v uci_get_var >/dev/null 2>&1; then uci_get_var "$1" "$2" "$3" 2>/dev/null || eval "$1=\$3"
    else _gu=$(uci_get_default "$2" "$3" 2>/dev/null || printf '%s' "$3"); eval "$1=\$_gu"; fi
}

guard_geo_discover_proxy_route() {
    _GUARD_GEO_PROXY_URL=; _GUARD_GEO_PROXY_AUTH=; _GUARD_GEO_ROUTE=; _GUARD_GEO_ROUTE_REASON=
    if [ -n "${GUARD_OPENCLASH_PROXY_URL:-}" ]; then
        case $GUARD_OPENCLASH_PROXY_URL in
            http://*|https://*|socks5://*|socks5h://*)
                _GUARD_GEO_PROXY_URL=$GUARD_OPENCLASH_PROXY_URL; _GUARD_GEO_ROUTE=${GUARD_GEO_ROUTE:-openclash-override}
                _GUARD_GEO_PROXY_AUTH=${GUARD_OPENCLASH_PROXY_AUTH:-}; return 0 ;;
            *) _GUARD_GEO_ROUTE_REASON="GUARD_OPENCLASH_PROXY_URL is not a supported proxy URL"; return 1 ;;
        esac
    fi
    command -v uci >/dev/null 2>&1 || { _GUARD_GEO_ROUTE_REASON="OpenClash proxy listener cannot be discovered because uci is unavailable"; return 1; }
    command -v uci_preload >/dev/null 2>&1 && uci_preload openclash || true
    _guard_geo_uci_get _ggp openclash.config.mixed_port ""
    _ggk=mixed
    _guard_geo_valid_port "$_ggp" || { _guard_geo_uci_get _ggp openclash.config.http_port ""; _ggk=http; }
    _guard_geo_valid_port "$_ggp" || { _GUARD_GEO_ROUTE_REASON="OpenClash has no valid mixed_port or http_port in UCI"; return 1; }
    _GUARD_GEO_PROXY_URL="http://127.0.0.1:${_ggp}"; _GUARD_GEO_ROUTE="openclash-${_ggk}-${_ggp}"
    _guard_geo_uci_get _gga 'openclash.@authentication[0].enabled' 0
    if [ "$_gga" = 1 ]; then
        _guard_geo_uci_get _ggu 'openclash.@authentication[0].username' ""
        _guard_geo_uci_get _ggpw 'openclash.@authentication[0].password' ""
        [ -n "$_ggu" ] && [ -n "$_ggpw" ] || {
            _GUARD_GEO_ROUTE_REASON="OpenClash proxy authentication is enabled but credentials are incomplete"
            _GUARD_GEO_PROXY_URL=; _GUARD_GEO_ROUTE=; return 1
        }
        _GUARD_GEO_PROXY_AUTH="${_ggu}:${_ggpw}"
    fi
}

_guard_geo_print() {
    printf '{"ip":"%s","country":"%s"' "$(_guard_geo_json_string "$1")" "$(_guard_geo_json_string "$2")"
    _guard_geo_is_int "$3" && printf ',"asn":%s' "$3"
    printf ',"provider":"%s"}\n' "$(_guard_geo_json_string "$4")"
}

_guard_geo_emit_file() {
    _ggef_c=$(json_get "$1" country 2>/dev/null) || _ggef_c=
    [ -n "$_ggef_c" ] || return 1
    _guard_geo_print "$(json_get "$1" ip 2>/dev/null || true)" "$_ggef_c" \
        "$(json_get "$1" asn 2>/dev/null || true)" "$(json_get "$1" provider 2>/dev/null || true)"
}

guard_geo_cached_country() {
    _ggc_p=$(_guard_geo_cache_path "${1:-direct}" "${2:-}") || return $?
    [ -f "$_ggc_p" ] && json_get "$_ggc_p" country
}

guard_geo_lookup() {
    _ggl_kind=${1:-direct}; _ggl_route=${2:-}
    _ggl_cache=$(_guard_geo_cache_path "$_ggl_kind" "$_ggl_route") || return $?
    if [ -f "$_ggl_cache" ]; then
        _ggl_f=$(json_get "$_ggl_cache" fetchedAt 2>/dev/null) || _ggl_f=
        _ggl_t=$(json_get "$_ggl_cache" ttlSeconds 2>/dev/null) || _ggl_t=300
        if _guard_geo_is_int "$_ggl_f" && _guard_geo_is_int "$_ggl_t"; then
            _ggl_age=$(($(date +%s) - _ggl_f))
            [ "$_ggl_age" -ge 0 ] && [ "$_ggl_age" -le "$_ggl_t" ] && { _guard_geo_emit_file "$_ggl_cache"; return $?; }
        fi
    fi
    _ggl_pf=${_GUARD_PREFLIGHT_POLICY_FILE:-${_GUARD_POLICY_FILE:-$(_guard_policy_default_path)}}
    [ -f "$_ggl_pf" ] || { [ -f "$_ggl_cache" ] && { _guard_geo_emit_file "$_ggl_cache"; return $?; }; printf '%s\n' "guard_geo: policy file missing" >&2; return 1; }
    _ggl_i=0; _ggl_ok=0
    while json_has "$_ggl_pf" "geoProviders.${_ggl_i}"; do
        _gid=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.id") || _gid=
        _gurl=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.url") || _gurl=
        _gto=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.timeoutSeconds") || _gto=3
        _gttl=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.cacheTtlSeconds") || _gttl=300
        _gipf=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.fields.ip") || _gipf=ip
        _gccf=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.fields.country") || _gccf=country
        _gasnf=$(json_get "$_ggl_pf" "geoProviders.${_ggl_i}.fields.asn") || _gasnf=
        _ggl_i=$((_ggl_i + 1))
        [ -n "$_gurl" ] || continue
        _guard_geo_is_int "$_gto" || _gto=3
        _gtmp=$(file_mktemp) || return 1; _grc=0
        case $_ggl_kind in
            direct) fetch_http_direct "$_gurl" "$_gtmp" "$_gto" || _grc=$? ;;
            route)
                [ -n "${_GUARD_GEO_PROXY_URL:-}" ] || { printf '%s\n' "guard_geo: proxy route is not available" >&2; rm -f "$_gtmp"; return 1; }
                fetch_http_proxy "$_gurl" "$_gtmp" "$_GUARD_GEO_PROXY_URL" "$_gto" "${_GUARD_GEO_PROXY_AUTH:-}" || _grc=$?
                ;;
        esac
        if [ "$_grc" -ne 0 ] || ! json_load "$_gtmp"; then rm -f "$_gtmp"; continue; fi
        _gip=$(json_get "$_gtmp" "$_gipf" 2>/dev/null) || _gip=
        _gcc=$(json_get "$_gtmp" "$_gccf" 2>/dev/null | tr 'A-Z' 'a-z' | tr -cd 'a-z') || _gcc=
        _gasn=
        if [ -n "$_gasnf" ]; then
            _gasn=$(json_get "$_gtmp" "$_gasnf" 2>/dev/null) || _gasn=
            case $_gasn in [Aa][Ss][0-9]*) _gasn=${_gasn#*[Ss]} ;; esac
            _guard_geo_is_int "$_gasn" || _gasn=
        fi
        rm -f "$_gtmp"
        [ "${#_gcc}" -eq 2 ] || continue
        _gdir=$(dirname "$_ggl_cache"); mkdir -p "$_gdir"
        if _gt2=$(file_mktemp "$_gdir"); then
            {
                printf '{"ip":"%s","country":"%s"' "$(_guard_geo_json_string "$_gip")" "$(_guard_geo_json_string "$_gcc")"
                _guard_geo_is_int "$_gasn" && printf ',"asn":%s' "$_gasn"
                printf ',"provider":"%s","fetchedAt":%s,"ttlSeconds":%s}\n' "$(_guard_geo_json_string "$_gid")" "$(date +%s)" "$_gttl"
            } > "$_gt2"
            file_atomic_replace "$_ggl_cache" "$_gt2" || true; rm -f "$_gt2"
        fi
        _guard_geo_print "$_gip" "$_gcc" "$_gasn" "$_gid"; _ggl_ok=1; break
    done
    [ "$_ggl_ok" = 1 ] && return 0
    [ -f "$_ggl_cache" ] && { cli_warn "geo lookup failed; using last-known-good cache" 2>/dev/null || true; _guard_geo_emit_file "$_ggl_cache"; return $?; }
    printf '%s\n' "guard_geo: all providers failed" >&2; return 1
}

guard_geo_detect_direct() { guard_geo_lookup direct; }
guard_geo_detect_route() { [ -n "${1:-}" ] || { printf '%s\n' "guard_geo_detect_route: missing route" >&2; return 2; }; guard_geo_lookup route "$1"; }
# END MODULE: guard-geo

# BEGIN MODULE: guard-policy
# Load/validate runtime policy JSON and decide path verdicts.
# Prefix: guard_policy_
_GUARD_POLICY_FILE=; _GUARD_NFT_FAMILY=inet; _GUARD_NFT_TABLE=openclash_guard
_GUARD_NFT_PREFIX=openclash-guard; _GUARD_POLICY_REVISION=
_GUARD_POLICY_STATE=disabled; _GUARD_POLICY_ENFORCEMENT=reject
_GUARD_POLICY_STATE_REASON=; _GUARD_POLICY_DEGRADED_COMPONENTS=

_guard_policy_default_path() { printf '%s\n' "${GUARD_POLICY_FILE:-/etc/openclash-guard/openclash-guard.json}"; }

_guard_policy_class_field() {
    _gpc_c=$(json_get "$_GUARD_POLICY_FILE" "services.${1}.protectionClass") || return 1
    json_get "$_GUARD_POLICY_FILE" "protectionClasses.${_gpc_c}.${2}"
}

guard_policy_validate_file() {
    _gpv_f=${1:-}
    [ -n "$_gpv_f" ] && [ -f "$_gpv_f" ] || { printf '%s\n' "guard_policy: missing policy file: ${_gpv_f:-}" >&2; return 1; }
    json_load "$_gpv_f" || { printf '%s\n' "guard_policy: invalid JSON: $_gpv_f" >&2; return 1; }
    printf '%s\n' "$_JSON_FLAT_DATA" | LC_ALL=C awk -F '\t' '
        {
            if ($0 == "" || $1 == "") next
            k = $1; v = $0; sub(/^[^\t]*\t/, "", v)
            if (k == "schemaVersion" && !gv++) ver = v
            else if (k == "nft.family" && !gf++) fam = v
            else if (k == "nft.table" && !gt++) tbl = v
            else if (k == "nft.commentPrefix" && !gp++) pfx = v
            else if (k == "protectionClasses" || index(k, "protectionClasses.") == 1) {
                has_cls = 1
                if (index(k, "protectionClasses.") == 1) {
                    np = split(substr(k, 19), p, "."); cls = p[1]
                    if (cls != "") {
                        if (!(cls in cs)) { cs[cls] = 1; clist[++nc] = cls }
                        if (np == 2 && !((cls, p[2]) in ch)) { ch[cls, p[2]] = 1; cv[cls, p[2]] = v }
                    }
                }
            } else if (k == "services" || index(k, "services.") == 1) {
                has_svc = 1
                if (index(k, "services.") == 1) {
                    np = split(substr(k, 10), p, "."); svc = p[1]
                    if (svc != "") {
                        if (!(svc in ss)) { ss[svc] = 1; slist[++ns] = svc }
                        if (np == 2 && p[2] == "protectionClass" && !(svc in scs)) { scs[svc] = 1; sc[svc] = v }
                    }
                }
            } else if (k == "gaming" || index(k, "gaming.") == 1) {
                has_game = 1
                if (k ~ /^gaming\.(udpPorts|udpSourcePorts|udpDestinationPorts|tcpPorts|protectedUdpPorts|destinationCidrs)(\.|$)/) {
                    d = split(k, p, ".")
                    if (d == 2 && v == "[]") next
                    if (d != 3 || p[3] !~ /^[0-9]+$/) { gbad = 1; next }
                    if (p[2] != "destinationCidrs") {
                        if (v !~ /^[0-9]+$/ || length(v) > 5 || v + 0 < 1 || v + 0 > 65535) gbad = 1
                        next
                    }
                    c = split(v, cidr, "/")
                    if (c > 2 || (c == 2 && (cidr[2] !~ /^[0-9]+$/ || length(cidr[2]) > 2 || cidr[2] + 0 > 32))) gbad = 1
                    if (split(cidr[1], o, ".") != 4) gbad = 1
                    for (i = 1; i <= 4; i++) if (o[i] !~ /^[0-9]+$/ || length(o[i]) > 3 || o[i] + 0 > 255) gbad = 1
                }
            }
        }
        END {
            if (ver != "1") { print "guard_policy: unsupported schemaVersion: " (ver != "" ? ver : "missing") > "/dev/stderr"; exit 1 }
            if (fam == "" || tbl == "" || pfx == "") { print "guard_policy: missing nft config" > "/dev/stderr"; exit 1 }
            if (fam !~ /^(inet|ip|ip6)$/) { print "guard_policy: invalid nft.family" > "/dev/stderr"; exit 1 }
            if (tbl !~ /^[A-Za-z][A-Za-z0-9_]*$/) { print "guard_policy: invalid nft.table" > "/dev/stderr"; exit 1 }
            if (pfx !~ /^[a-z][a-z0-9-]*$/) { print "guard_policy: invalid nft.commentPrefix" > "/dev/stderr"; exit 1 }
            if (!has_cls || !has_svc || !has_game) { print "guard_policy: missing required top-level section" > "/dev/stderr"; exit 1 }
            for (i = 1; i <= nc; i++) {
                cls = clist[i]; da = cv[cls, "directAllowed"]
                dr = ((cls, "directRequiresSupportedRegion") in cv) ? cv[cls, "directRequiresSupportedRegion"] : "false"
                fm = cv[cls, "failMode"]; qc = cv[cls, "quic"]; ks = cv[cls, "firewallKillSwitch"]
                if ((da != "true" && da != "false") || (dr != "true" && dr != "false") || \
                    (fm != "reject" && fm != "allow") || (qc != "proxy-or-reject" && qc != "reject" && qc != "allow") || \
                    (ks != "true" && ks != "false")) {
                    print "guard_policy: invalid protectionClass " cls > "/dev/stderr"; exit 1
                }
            }
            for (i = 1; i <= ns; i++) {
                svc = slist[i]; cls = sc[svc]
                if (cls == "" || !(cls in cs)) { print "guard_policy: invalid service class on " svc > "/dev/stderr"; exit 1 }
            }
            if (gbad) { print "guard_policy: invalid gaming list" > "/dev/stderr"; exit 1 }
        }
    '
}

guard_policy_load() {
    _gpl_p=${1:-$(_guard_policy_default_path)}
    guard_policy_validate_file "$_gpl_p" || return $?
    _GUARD_POLICY_FILE=$_gpl_p
    _gpl_v=$(printf '%s\n' "$_JSON_FLAT_DATA" | LC_ALL=C awk -F '\t' '
        {
            if ($0 == "" || $1 == "") next
            v = $0; sub(/^[^\t]*\t/, "", v)
            if ($1 == "nft.family" && !gf++) fam = v
            else if ($1 == "nft.table" && !gt++) tbl = v
            else if ($1 == "nft.commentPrefix" && !gp++) pfx = v
            else if ($1 == "revision" && !gr++) rev = v
        }
        END { printf "=%s\n=%s\n=%s\n=%s\n", fam, tbl, pfx, rev }
    ')
    { IFS= read -r _GUARD_NFT_FAMILY; IFS= read -r _GUARD_NFT_TABLE; IFS= read -r _GUARD_NFT_PREFIX; IFS= read -r _GUARD_POLICY_REVISION; } <<EOF
$_gpl_v
EOF
    _GUARD_NFT_FAMILY=${_GUARD_NFT_FAMILY#=}; _GUARD_NFT_TABLE=${_GUARD_NFT_TABLE#=}
    _GUARD_NFT_PREFIX=${_GUARD_NFT_PREFIX#=}; _GUARD_POLICY_REVISION=${_GUARD_POLICY_REVISION#=}
}

guard_firewall_table_state() {
    command -v nft >/dev/null 2>&1 || { printf 'unavailable\n'; return 0; }
    nft_table_exists "${_GUARD_NFT_FAMILY:-inet}" "${_GUARD_NFT_TABLE:-openclash_guard}" && printf 'active\n' || printf 'absent\n'
}

guard_policy_needs_failclosed() {
    [ -n "${_GUARD_POLICY_FILE:-}" ] && json_load "$_GUARD_POLICY_FILE" >/dev/null 2>&1 || return 1
    printf '%s\n' "$_JSON_FLAT_DATA" | LC_ALL=C awk -F '\t' '
        index($1, "services.") == 1 {
            np = split(substr($1, 10), p, "."); s = p[1]
            if (s != "" && np == 2 && p[2] == "protectionClass" && !(s in sc)) {
                v = $0; sub(/^[^\t]*\t/, "", v); sc[s] = v; sl[++ns] = s
            }
        }
        index($1, "protectionClasses.") == 1 {
            np = split(substr($1, 19), p, "."); c = p[1]; f = p[2]
            if (c != "" && np == 2 && (f == "firewallKillSwitch" || f == "directAllowed") && !((c, f) in cs)) {
                v = $0; sub(/^[^\t]*\t/, "", v); cs[c, f] = 1; cv[c, f] = v
            }
        }
        END {
            for (i = 1; i <= ns; i++) {
                c = sc[sl[i]]
                ks = ((c, "firewallKillSwitch") in cv) ? cv[c, "firewallKillSwitch"] : "false"
                da = ((c, "directAllowed") in cv) ? cv[c, "directAllowed"] : "true"
                if (ks == "true" || da == "false") exit 0
            }
            exit 1
        }
    '
}

_guard_policy_mark_degraded() {
    _GUARD_POLICY_STATE=degraded
    if [ -z "$_GUARD_POLICY_STATE_REASON" ]; then _GUARD_POLICY_STATE_REASON=$1
    elif [ "$_GUARD_POLICY_STATE_REASON" != "$1" ]; then _GUARD_POLICY_STATE_REASON=multiple-degraded-components; fi
    case " $_GUARD_POLICY_DEGRADED_COMPONENTS " in
        *" $2 "*) ;;
        *) _GUARD_POLICY_DEGRADED_COMPONENTS=${_GUARD_POLICY_DEGRADED_COMPONENTS:+${_GUARD_POLICY_DEGRADED_COMPONENTS} }${2} ;;
    esac
}

guard_policy_refresh_state() {
    _GUARD_POLICY_STATE=ok; _GUARD_POLICY_ENFORCEMENT=allow-proxy; _GUARD_POLICY_STATE_REASON=; _GUARD_POLICY_DEGRADED_COMPONENTS=
    [ "${_GUARD_UCI_ENABLED:-1}" = 0 ] && { _GUARD_POLICY_STATE=disabled; _GUARD_POLICY_ENFORCEMENT=disabled; _GUARD_POLICY_STATE_REASON=guard-disabled; return 0; }
    _gps_fc=0
    guard_policy_needs_failclosed && _gps_fc=1 || true
    [ "$_gps_fc" = 1 ] && [ "$_GUARD_DNS_DOMAIN_SET" = unavailable ] && {
        _GUARD_POLICY_ENFORCEMENT=reject; _guard_policy_mark_degraded domain-set-backend-unavailable dns.domainSetBackend
    }
    if [ "$_GUARD_OC_HEALTHY" != 1 ] && { [ "${_GUARD_UCI_KILL_SWITCH:-1}" = 1 ] || [ "$_gps_fc" = 1 ]; }; then
        _GUARD_POLICY_ENFORCEMENT=reject; _guard_policy_mark_degraded openclash-unhealthy openclash.healthy
    fi
}

guard_policy_port_in_list() {
    _gpi_l=$(json_list "$_GUARD_POLICY_FILE" "$2" 2>/dev/null) || return 1
    for _gpi_i in $_gpi_l; do [ "$_gpi_i" = "$1" ] && return 0; done; return 1
}

guard_policy_region_allowed() {
    [ -n "${2:-}" ] || return 1
    _gpra_l=$(json_list "$_GUARD_POLICY_FILE" "services.${1}.allowedRegions" 2>/dev/null) || return 1
    for _gpra_i in $_gpra_l; do [ "$_gpra_i" = "$2" ] && return 0; done; return 1
}

guard_policy_eval() {
    _gpe_s=${1:-}; _gpe_pr=${2:-}; _gpe_dp=${3:-}; _gpe_sr=${4:-}; _gpe_ds=${5:-}; _gpe_sp=${6:-}; _gpe_g=0
    if [ -n "$_gpe_dp" ] && guard_policy_port_in_list "$_gpe_dp" gaming.protectedUdpPorts; then _gpe_g=0
    elif guard_game_flow_eligible "$_gpe_pr" "$_gpe_sp" "$_gpe_dp" "$_gpe_sr" "$_gpe_ds"; then _gpe_g=1; fi
    if [ "$_GUARD_POLICY_ENFORCEMENT" = reject ] || [ "$_GUARD_OC_HEALTHY" != 1 ]; then
        [ -n "$_gpe_s" ] || { printf 'reject\n'; return 0; }
        _gpe_ks=$(_guard_policy_class_field "$_gpe_s" firewallKillSwitch 2>/dev/null) || _gpe_ks=false
        { [ "$_gpe_ks" = true ] || [ "${_GUARD_UCI_KILL_SWITCH:-1}" = 1 ]; } && { printf 'reject\n'; return 0; }
    fi
    if [ -n "$_gpe_s" ]; then
        _gpe_da=$(_guard_policy_class_field "$_gpe_s" directAllowed) || _gpe_da=false
        _gpe_fm=$(_guard_policy_class_field "$_gpe_s" failMode) || _gpe_fm=reject
        _gpe_px=0; [ "$_GUARD_PROXY_HEALTHY" = 1 ] && guard_policy_region_allowed "$_gpe_s" "$_GUARD_PROXY_REGION" && _gpe_px=1
        if [ "$_gpe_da" = false ]; then
            [ "$_gpe_px" = 1 ] && printf 'reject-direct\n' || printf 'reject\n'; return 0
        fi
        _gpe_dr=$(_guard_policy_class_field "$_gpe_s" directRequiresSupportedRegion 2>/dev/null) || _gpe_dr=false
        if [ "$_gpe_dr" = true ]; then
            guard_policy_region_allowed "$_gpe_s" "$_GUARD_NET_DIRECT_REGION" && { printf 'allow-direct\n'; return 0; }
            [ "$_gpe_px" = 1 ] && printf 'allow-proxy\n' || printf 'reject\n'; return 0
        fi
        [ "$_gpe_g" = 1 ] && { printf 'allow-direct\n'; return 0; }
        [ "$_gpe_px" = 1 ] && { printf 'allow-proxy\n'; return 0; }
        printf '%s\n' "$_gpe_fm"; return 0
    fi
    [ "$_gpe_g" = 1 ] && printf 'allow-direct\n' || printf 'allow-proxy\n'
}

guard_policy_json_extra() {
    printf '"state":"%s","enforcement":"%s","policyRevision":"%s","stateReason":"%s","degradedComponents":[' \
        "$(_guard_env_json_string "$_GUARD_POLICY_STATE")" "$(_guard_env_json_string "$_GUARD_POLICY_ENFORCEMENT")" \
        "$(_guard_env_json_string "$_GUARD_POLICY_REVISION")" "$(_guard_env_json_string "$_GUARD_POLICY_STATE_REASON")"
    _gpje_f=1
    for _gpje_c in $_GUARD_POLICY_DEGRADED_COMPONENTS; do
        [ "$_gpje_f" = 1 ] && _gpje_f=0 || printf ','
        printf '"%s"' "$(_guard_env_json_string "$_gpje_c")"
    done
    printf ']'
}
# END MODULE: guard-policy

# BEGIN MODULE: lock
# Directory lock with timeout using atomic mkdir.
# Prefix: lock_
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
# END MODULE: lock

# BEGIN MODULE: guard-state
# Shared runtime lock and distribution receipt helpers for openclash-guard.
_GUARD_LOCK_HELD=0

_guard_lock_path() { printf '%s\n' "${GUARD_LOCK_PATH:-/var/lock/openclash-guard.lock}"; }
_guard_lock_acquire() { lock_acquire "$(_guard_lock_path)" "${GUARD_LOCK_TIMEOUT:-30}" && _GUARD_LOCK_HELD=1; }
_guard_lock_release() { [ "$_GUARD_LOCK_HELD" = 1 ] || return 0; lock_release "$(_guard_lock_path)" || true; _GUARD_LOCK_HELD=0; }

_guard_distribution_state_path() {
    if [ -n "${GUARD_DISTRIBUTION_STATE_FILE:-}" ]; then printf '%s\n' "$GUARD_DISTRIBUTION_STATE_FILE"
    elif [ -n "${GUARD_POLICY_FILE:-}" ]; then printf '%s/distribution-state\n' "$(dirname "$GUARD_POLICY_FILE")"
    else printf '%s/etc/openclash-guard/distribution-state\n' "${GUARD_PREFIX:-}"; fi
}

_guard_distribution_selected() {
    _gds_f=$(_guard_distribution_state_path)
    [ -f "$_gds_f" ] || return 1
    while IFS= read -r _gds_l || [ -n "$_gds_l" ]; do
        case $_gds_l in selectedSource=*) printf '%s\n' "${_gds_l#selectedSource=}"; return 0 ;; esac
    done < "$_gds_f"
}

_guard_distribution_selected_or_none() {
    _gdson=$(_guard_distribution_selected 2>/dev/null) || _gdson=
    printf '%s\n' "${_gdson:-none}"
}

_guard_distribution_record() {
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && return 0
    _gdr_f=$(_guard_distribution_state_path)
    if [ "${4:-0}" = 1 ] && [ -f "$_gdr_f" ]; then
        _gdr_s=; _gdr_p=; _gdr_t=; _gdr_gs=0; _gdr_gp=0; _gdr_gt=0
        while IFS= read -r _gdr_l || [ -n "$_gdr_l" ]; do
            case $_gdr_l in
                selectedSource=*) [ "$_gdr_gs" = 0 ] && { _gdr_s=${_gdr_l#selectedSource=}; _gdr_gs=1; } ;;
                policyURL=*) [ "$_gdr_gp" = 0 ] && { _gdr_p=${_gdr_l#policyURL=}; _gdr_gp=1; } ;;
                templatesURL=*) [ "$_gdr_gt" = 0 ] && { _gdr_t=${_gdr_l#templatesURL=}; _gdr_gt=1; } ;;
            esac
        done < "$_gdr_f"
        [ "$_gdr_s" = "$1" ] && [ "$_gdr_p" = "${2:-}" ] && [ "$_gdr_t" = "${3:-}" ] && return 0
    fi
    mkdir -p "$(dirname "$_gdr_f")"
    _gdr_tmp=$(file_mktemp "$(dirname "$_gdr_f")") || return 1
    printf 'selectedSource=%s\npolicyURL=%s\ntemplatesURL=%s\nlastRefresh=%s\n' \
        "$1" "${2:-}" "${3:-}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$_gdr_tmp"
    file_atomic_replace "$_gdr_f" "$_gdr_tmp" || { rm -f "$_gdr_tmp"; return 1; }
    rm -f "$_gdr_tmp"
}
# END MODULE: guard-state

# BEGIN MODULE: guard-rules
# Guard-owned local and remote custom-rule staging.
# Prefix: guard_rules_
_GUARD_RULES_MAX_REMOTE_BYTES=262144
_GUARD_RULES_SYNC_INTERVAL_DEFAULT=10800

guard_rules_dir() { printf '%s\n' "${GUARD_RULES_DIR:-${GUARD_PREFIX:-}/etc/openclash-guard/rules}"; }
guard_rules_config() { printf '%s\n' "${GUARD_RULES_CONFIG:-$(guard_rules_dir)/sources.tsv}"; }
guard_rules_local_file() { case ${1:-} in direct|proxy) printf '%s/local-%s.tsv\n' "$(guard_rules_dir)" "$1" ;; *) return 2 ;; esac; }
guard_rules_remote_file() { case ${1:-} in direct|proxy) printf '%s/remote-%s.tsv\n' "$(guard_rules_dir)" "$1" ;; *) return 2 ;; esac; }
guard_rules_sources_dir() { printf '%s/sources\n' "$(guard_rules_dir)"; }
guard_rules_providers_dir() { printf '%s/providers\n' "$(guard_rules_dir)"; }
guard_rules_error() { printf 'error: %s\n' "$*" >&2; }
guard_rules_staged_notice() { printf '%s\n' "rules staged, not yet active; activation is provided by the separate Guard overlay command and is not performed by this rules module"; }

guard_rules_make_stage() {
    _grms_b=$(guard_rules_dir); mkdir -p "$_grms_b"
    _grms_s=$(file_mktemp "$_grms_b") || return 1; rm -f "$_grms_s"
    mkdir -p "$_grms_s/sources/direct" "$_grms_s/sources/proxy" "$_grms_s/providers"; printf '%s\n' "$_grms_s"
}

guard_rules_remove_stage() {
    [ -n "${1:-}" ] || return 0
    case $1 in "$(guard_rules_dir)"/*) rm -rf "$1" ;; *) guard_rules_error "refusing to remove a non-Guard staging path"; return 1 ;; esac
}

guard_rules_ensure_empty_file() {
    [ -f "$1" ] && return 0
    _gree_d=$(dirname "$1"); mkdir -p "$_gree_d"; _gree_t=$(file_mktemp "$_gree_d") || return 1; : > "$_gree_t"
    file_atomic_replace "$1" "$_gree_t" || { rm -f "$_gree_t"; return 1; }; rm -f "$_gree_t"
}

guard_rules_ensure_layout() {
    mkdir -p "$(guard_rules_dir)" "$(guard_rules_sources_dir)/direct" "$(guard_rules_sources_dir)/proxy" "$(guard_rules_providers_dir)" "$(dirname "$(guard_rules_config)")"
    for _gre_f in "$(guard_rules_local_file direct)" "$(guard_rules_local_file proxy)" "$(guard_rules_remote_file direct)" "$(guard_rules_remote_file proxy)" "$(guard_rules_config)"; do
        guard_rules_ensure_empty_file "$_gre_f"
    done
}

guard_rules_bad_chars() { LC_ALL=C awk 'BEGIN{b=0}{if(NR>1||$0~/[[:space:][:cntrl:]]/)b=1}END{exit b}'; }

guard_rules_validate_url() {
    [ -n "${1:-}" ] && printf '%s' "$1" | guard_rules_bad_chars || return 1
    _GR_V=$1 LC_ALL=C awk 'BEGIN{
        v=ENVIRON["_GR_V"]; if(v!~/^https:\/\//)exit 1; r=v; sub(/^https:\/\//,"",r)
        s=index(r,"/"); if(s<=1)exit 1; h=substr(r,1,s-1); p=substr(r,s)
        if((h!="raw.githubusercontent.com"&&h!="gist.githubusercontent.com")||p=="/"||p==""||h~/[:@]/||index(p,"?")||index(p,"#")||index(p,"\\"))exit 1
        c=split(p,a,"/"); if(c<5||a[2]==""||a[3]==""||a[4]==""||a[5]==""||(h=="gist.githubusercontent.com"&&a[4]!="raw"))exit 1
    }'
}

_guard_rules_awk() {
    _GR_AK=$1 _GR_AM=${2:-} _GR_AV=${3:-} LC_ALL=C awk '
        function vd(v, c,i,l,a){if(length(v)<1||length(v)>253||v~/[^A-Za-z0-9.-]|^[-.]|[-.]$|\.\./)return 0;c=split(v,a,".");if(c<1)return 0;for(i=1;i<=c;i++){l=a[i];if(length(l)<1||length(l)>63||(length(l)==1?l!~/^[A-Za-z0-9]$/:l!~/^[A-Za-z0-9][A-Za-z0-9-]*[A-Za-z0-9]$/))return 0};return 1}
        function vk(v){if(length(v)<1||length(v)>253)return 0;return length(v)==1?(v~/^[A-Za-z0-9]$/):(v~/^[A-Za-z0-9][A-Za-z0-9._-]*[A-Za-z0-9]$/)}
        function vc(v, p,ad,pf,o,i,x){if(split(v,p,"/")!=2)return 0;ad=p[1];pf=p[2];if(split(ad,o,".")!=4)return 0;for(i=1;i<=4;i++){x=o[i];if(x!~/^[0-9]+$/||length(x)>3||(length(x)>1&&substr(x,1,1)=="0")||x+0>255)return 0};if(pf!~/^[0-9]+$/||length(pf)>2||(length(pf)>1&&substr(pf,1,1)=="0")||pf+0>32)return 0;return 1}
        BEGIN{
            m=ENVIRON["_GR_AM"]; v=ENVIRON["_GR_AV"]; ak=ENVIRON["_GR_AK"]+0
            if(m=="domain")exit !vd(v); if(m=="keyword")exit !vk(v); if(m=="cidr")exit !vc(v)
        }
        {
            if($0==""||substr($0,1,1)=="#")next; if($0~/[[:space:][:cntrl:]]/)exit 1
            c=index($0,","); if(c<=1)exit 1; k=substr($0,1,c-1); val=substr($0,c+1); if(val==""||index(val,",")>0)exit 1
            if(k=="DOMAIN"||k=="DOMAIN-SUFFIX"){val=tolower(val);if(!vd(val))exit 1}
            else if(k=="DOMAIN-KEYWORD"){if(!ak)exit 1;val=tolower(val);if(!vk(val))exit 1}
            else if(k=="IP-CIDR"){if(!vc(val))exit 1} else exit 1
            n=k","val; if(m=="validate"){if(n!=$0)exit 1} else print n
        }
    ' ${4:+"$4"}
}

guard_rules_validate_domain() { _guard_rules_awk 0 domain "${1:-}" </dev/null; }
guard_rules_validate_keyword() { _guard_rules_awk 1 keyword "${1:-}" </dev/null; }
guard_rules_validate_ipv4_cidr() { _guard_rules_awk 0 cidr "${1:-}" </dev/null; }
guard_rules_validate_rule_file() { [ -f "${1:-}" ] && _guard_rules_awk "${2:-0}" validate "" "$1"; }

guard_rules_normalize_entry() {
    _grn_e=${1:-}; _grn_ak=${2:-0}
    [ -n "$_grn_e" ] && printf '%s' "$_grn_e" | guard_rules_bad_chars || return 1
    case $_grn_e in *,*) ;; *) return 1 ;; esac
    _grn_k=${_grn_e%%,*}; _grn_v=${_grn_e#*,}
    case $_grn_v in *,*|'') return 1 ;; esac
    case $_grn_k in
        DOMAIN|DOMAIN-SUFFIX) _grn_v=$(printf '%s' "$_grn_v" | LC_ALL=C tr '[:upper:]' '[:lower:]'); guard_rules_validate_domain "$_grn_v" || return 1 ;;
        DOMAIN-KEYWORD) [ "$_grn_ak" = 1 ] || return 1; _grn_v=$(printf '%s' "$_grn_v" | LC_ALL=C tr '[:upper:]' '[:lower:]'); guard_rules_validate_keyword "$_grn_v" || return 1 ;;
        IP-CIDR) guard_rules_validate_ipv4_cidr "$_grn_v" || return 1 ;;
        *) return 1 ;;
    esac
    printf '%s,%s\n' "$_grn_k" "$_grn_v"
}

guard_rules_normalize_remote_file() {
    _guard_rules_awk 1 emit "" "$1" > "$2" || { : > "$2"; return 1; }
    LC_ALL=C sort -u "$2" -o "$2"
}

guard_rules_source_id() {
    if command -v file_sha256_stdin >/dev/null 2>&1; then printf '%s' "$1" | file_sha256_stdin
    else _grsi_t=$(file_mktemp) || return 1; printf '%s' "$1" > "$_grsi_t"; _grsi_d=$(file_sha256 "$_grsi_t") || { rm -f "$_grsi_t"; return 1; }; rm -f "$_grsi_t"; printf '%s\n' "$_grsi_d"; fi
}

guard_rules_source_file() { printf '%s/%s/%s.tsv\n' "$1" "$2" "$(guard_rules_source_id "$3")"; }

guard_rules_validate_sources_file() {
    [ -f "${1:-}" ] || return 1
    while IFS="$(printf '\t')" read -r _grvs_sc _grvs_u _grvs_ex || [ -n "${_grvs_sc:-}" ]; do
        case ${_grvs_sc:-} in ''|'#'*) continue ;; direct|proxy) ;; *) return 1 ;; esac
        [ -n "${_grvs_u:-}" ] && [ -z "${_grvs_ex:-}" ] && guard_rules_validate_url "$_grvs_u" || return 1
    done < "$1"
}

guard_rules_collect_sources() {
    : > "$4"
    while IFS="$(printf '\t')" read -r _grcs_sc _grcs_u _ || [ -n "${_grcs_sc:-}" ]; do
        [ "${_grcs_sc:-}" = "$3" ] && [ -n "${_grcs_u:-}" ] || continue
        _grcs_sf=$(guard_rules_source_file "$2" "$3" "$_grcs_u"); [ -f "$_grcs_sf" ] && cat "$_grcs_sf" >> "$4"
    done < "$1"
    LC_ALL=C sort -u "$4" -o "$4"
}

guard_rules_render_provider() {
    case $1 in
        domain) awk -F ',' '$1=="DOMAIN"{print $2}$1=="DOMAIN-SUFFIX"{print "+."$2}$1=="DOMAIN-KEYWORD"{print "*"$2"*"}' "$2" "$3" ;;
        ip) awk -F ',' '$1=="IP-CIDR"{print "IP-CIDR,"$2",no-resolve"}' "$2" "$3" ;;
        *) return 2 ;;
    esac | LC_ALL=C sort -u | awk 'BEGIN{print "payload:"}NF{printf "  - '\''%s'\''\n",$0}' > "$4"
}

guard_rules_render_all() {
    mkdir -p "$5"
    while IFS=' ' read -r _grra_n _grra_b _grra_f; do
        case $_grra_n in Custom_Direct_*) _grra_l=$1; _grra_r=$3 ;; Custom_Proxy_*) _grra_l=$2; _grra_r=$4 ;; *) return 2 ;; esac
        case $_grra_b in domain) _grra_k=domain ;; classical) _grra_k=ip ;; *) return 2 ;; esac
        guard_rules_render_provider "$_grra_k" "$_grra_l" "$_grra_r" "$5/$_grra_f" || return $?
    done <<EOF
$(guard_overlay_provider_specs)
EOF
}

guard_rules_publish_providers() {
    _grpp_d=$(guard_rules_providers_dir); mkdir -p "$_grpp_d"
    while IFS=' ' read -r _ _ _grpp_n; do
        [ -n "$_grpp_n" ] || continue
        [ -f "$_grpp_d/$_grpp_n" ] && cmp -s "$_grpp_d/$_grpp_n" "$1/$_grpp_n" && continue
        file_atomic_replace "$_grpp_d/$_grpp_n" "$1/$_grpp_n" || return 1
    done <<EOF
$(guard_overlay_provider_specs)
EOF
}

guard_rules_init() {
    guard_rules_ensure_layout; _gri_st=$(guard_rules_make_stage) || return 1
    if guard_rules_render_all "$(guard_rules_local_file direct)" "$(guard_rules_local_file proxy)" \
        "$(guard_rules_remote_file direct)" "$(guard_rules_remote_file proxy)" "$_gri_st/providers" && \
        guard_rules_publish_providers "$_gri_st/providers"; then
        guard_rules_remove_stage "$_gri_st"; guard_rules_staged_notice
    else guard_rules_remove_stage "$_gri_st"; return 1; fi
}

guard_rules_local_mutate() {
    _grl_sc=$1; _grl_act=$2; _grl_ent=$3
    case $_grl_sc in direct|proxy) ;; *) return 2 ;; esac
    _grl_norm=$(guard_rules_normalize_entry "$_grl_ent" 0) || { guard_rules_error "invalid local rule; expected DOMAIN, DOMAIN-SUFFIX, or IP-CIDR"; return 1; }
    guard_rules_ensure_layout; _grl_loc=$(guard_rules_local_file "$_grl_sc")
    guard_rules_validate_rule_file "$_grl_loc" 0 || { guard_rules_error "Guard local rule state is invalid"; return 1; }
    _grl_st=$(guard_rules_make_stage) || return 1; _grl_new="$_grl_st/local-$_grl_sc.tsv"
    if [ "$_grl_act" = add ]; then _GRW=$_grl_norm awk 'BEGIN{w=ENVIRON["_GRW"]}$0==w{f=1}{print}END{if(!f)print w}' "$_grl_loc" > "$_grl_new"
    else _GRW=$_grl_norm awk 'BEGIN{w=ENVIRON["_GRW"]}$0!=w{print}' "$_grl_loc" > "$_grl_new"; fi
    LC_ALL=C sort -u "$_grl_new" -o "$_grl_new"
    _grl_ld=$(guard_rules_local_file direct); _grl_lp=$(guard_rules_local_file proxy)
    [ "$_grl_sc" = direct ] && _grl_ld=$_grl_new || _grl_lp=$_grl_new
    if guard_rules_render_all "$_grl_ld" "$_grl_lp" "$(guard_rules_remote_file direct)" "$(guard_rules_remote_file proxy)" "$_grl_st/providers" && \
        file_atomic_replace "$_grl_loc" "$_grl_new" && guard_rules_publish_providers "$_grl_st/providers"; then
        guard_rules_remove_stage "$_grl_st"; guard_rules_staged_notice
    else guard_rules_remove_stage "$_grl_st"; return 1; fi
}

guard_rules_list_local() {
    case ${1:-} in
        direct|proxy) _grll_f=$(guard_rules_local_file "$1"); [ -f "$_grll_f" ] && cat "$_grll_f" || true ;;
        '') guard_rules_list_local direct; guard_rules_list_local proxy ;;
        *) return 2 ;;
    esac
}

guard_rules_local_has_entries() {
    case ${1:-} in
        direct|proxy) [ -s "$(guard_rules_local_file "$1")" ] ;;
        '') [ -s "$(guard_rules_local_file direct)" ] || [ -s "$(guard_rules_local_file proxy)" ] ;;
        *) return 2 ;;
    esac
}

guard_rules_config_mutate() {
    _grc_sc=$1; _grc_act=$2; _grc_u=$3
    case $_grc_sc in direct|proxy) ;; *) return 2 ;; esac
    guard_rules_validate_url "$_grc_u" || { guard_rules_error "only HTTPS raw.githubusercontent.com or gist.githubusercontent.com URLs are accepted"; return 1; }
    guard_rules_ensure_layout; _grc_cfg=$(guard_rules_config)
    guard_rules_validate_sources_file "$_grc_cfg" || { guard_rules_error "Guard source configuration is invalid"; return 1; }
    _grc_st=$(guard_rules_make_stage) || return 1; _grc_new="$_grc_st/sources.tsv"
    _GR_ACT=$_grc_act _GR_SC=$_grc_sc _GR_U=$_grc_u awk -F '\t' '
        BEGIN{a=ENVIRON["_GR_ACT"];s=ENVIRON["_GR_SC"];u=ENVIRON["_GR_U"]}
        $1==s&&$2==u{f=1;if(a!="add")next}{print}
        END{if(a=="add"&&!f)print s "\t" u}
    ' "$_grc_cfg" > "$_grc_new"
    _grc_rd="$_grc_st/remote-direct.tsv"; _grc_rp="$_grc_st/remote-proxy.tsv"
    guard_rules_collect_sources "$_grc_new" "$(guard_rules_sources_dir)" direct "$_grc_rd"
    guard_rules_collect_sources "$_grc_new" "$(guard_rules_sources_dir)" proxy "$_grc_rp"
    if guard_rules_render_all "$(guard_rules_local_file direct)" "$(guard_rules_local_file proxy)" "$_grc_rd" "$_grc_rp" "$_grc_st/providers" && \
        file_atomic_replace "$_grc_cfg" "$_grc_new" && file_atomic_replace "$(guard_rules_remote_file direct)" "$_grc_rd" && \
        file_atomic_replace "$(guard_rules_remote_file proxy)" "$_grc_rp" && guard_rules_publish_providers "$_grc_st/providers"; then
        guard_rules_remove_stage "$_grc_st"; guard_rules_staged_notice
    else guard_rules_remove_stage "$_grc_st"; return 1; fi
}

guard_rules_sync_run() {
    guard_rules_ensure_layout; _grs_cfg=$(guard_rules_config)
    guard_rules_validate_sources_file "$_grs_cfg" || { guard_rules_error "Guard source configuration is invalid; keeping last-good staged rules"; return 1; }
    _grs_st=$(guard_rules_make_stage) || return 1; _grs_ok=1
    while IFS="$(printf '\t')" read -r _grs_sc _grs_u _ || [ -n "${_grs_sc:-}" ]; do
        case ${_grs_sc:-} in ''|'#'*) continue ;; esac
        _grs_raw=$(file_mktemp "$_grs_st") || { _grs_ok=0; break; }
        fetch_atomic "$_grs_u" "$_grs_raw" "" "" "$_GUARD_RULES_MAX_REMOTE_BYTES" 1 || { _grs_ok=0; break; }
        _grs_by=$(wc -c < "$_grs_raw" | tr -d '[:space:]')
        case $_grs_by in ''|*[!0-9]*) _grs_ok=0; break ;; esac
        [ "$_grs_by" -le "$_GUARD_RULES_MAX_REMOTE_BYTES" ] || { guard_rules_error "remote rule source exceeds ${_GUARD_RULES_MAX_REMOTE_BYTES} bytes: $_grs_u"; _grs_ok=0; break; }
        _grs_snap=$(guard_rules_source_file "$_grs_st/sources" "$_grs_sc" "$_grs_u"); mkdir -p "$(dirname "$_grs_snap")"
        guard_rules_normalize_remote_file "$_grs_raw" "$_grs_snap" || { guard_rules_error "remote rule source has invalid matcher data: $_grs_u"; _grs_ok=0; break; }
    done < "$_grs_cfg"
    [ "$_grs_ok" = 1 ] || { guard_rules_remove_stage "$_grs_st"; guard_rules_error "sync failed; keeping last-good remote snapshots and providers"; return 1; }
    _grs_rd="$_grs_st/remote-direct.tsv"; _grs_rp="$_grs_st/remote-proxy.tsv"
    guard_rules_collect_sources "$_grs_cfg" "$_grs_st/sources" direct "$_grs_rd"
    guard_rules_collect_sources "$_grs_cfg" "$_grs_st/sources" proxy "$_grs_rp"
    if ! guard_rules_render_all "$(guard_rules_local_file direct)" "$(guard_rules_local_file proxy)" "$_grs_rd" "$_grs_rp" "$_grs_st/providers" || \
        ! file_atomic_replace "$(guard_rules_remote_file direct)" "$_grs_rd" || ! file_atomic_replace "$(guard_rules_remote_file proxy)" "$_grs_rp"; then
        guard_rules_remove_stage "$_grs_st"; return 1
    fi
    mkdir -p "$(guard_rules_sources_dir)/direct" "$(guard_rules_sources_dir)/proxy"
    while IFS="$(printf '\t')" read -r _grs_sc _grs_u _ || [ -n "${_grs_sc:-}" ]; do
        case ${_grs_sc:-} in ''|'#'*) continue ;; esac
        file_atomic_replace "$(guard_rules_source_file "$(guard_rules_sources_dir)" "$_grs_sc" "$_grs_u")" \
            "$(guard_rules_source_file "$_grs_st/sources" "$_grs_sc" "$_grs_u")" || { guard_rules_remove_stage "$_grs_st"; return 1; }
    done < "$_grs_cfg"
    guard_rules_publish_providers "$_grs_st/providers" || { guard_rules_remove_stage "$_grs_st"; return 1; }
    guard_rules_remove_stage "$_grs_st"; guard_rules_staged_notice
}

guard_rules_sync_list() {
    _grsl_cfg=$(guard_rules_config); [ -f "$_grsl_cfg" ] || return 0
    case ${1:-} in
        direct|proxy) _GRS=$1 awk -F '\t' '$1==ENVIRON["_GRS"]{print}' "$_grsl_cfg" ;;
        '') cat "$_grsl_cfg" ;; *) return 2 ;;
    esac
}

guard_rules_sync_interval() {
    _grsi_v=${GUARD_RULES_SYNC_INTERVAL:-$_GUARD_RULES_SYNC_INTERVAL_DEFAULT}
    case $_grsi_v in ''|*[!0-9]*) return 1 ;; esac; [ "$_grsi_v" -gt 0 ] && printf '%s\n' "$_grsi_v"
}

guard_rules_sync_watch() {
    [ "${GUARD_RULES_ALLOW_WATCH:-0}" = 1 ] || { guard_rules_error "sync watch is internal-only; set GUARD_RULES_ALLOW_WATCH=1 explicitly"; return 2; }
    _grsw_iv=$(guard_rules_sync_interval) || { guard_rules_error "GUARD_RULES_SYNC_INTERVAL must be a positive integer"; return 2; }
    trap '_guard_lock_release; exit 0' INT TERM; trap _guard_lock_release EXIT
    while :; do
        _grsw_rc=0
        if _guard_lock_acquire; then guard_rules_sync_run || _grsw_rc=$?; _guard_lock_release
        else _grsw_rc=$?; guard_rules_error "scheduled sync could not acquire the Guard lock"; fi
        [ "$_grsw_rc" -eq 0 ] || guard_rules_error "scheduled sync failed; last-good rules remain active"
        sleep "$_grsw_iv" || true
    done
}

guard_rules_purge() {
    _grp_d=$(guard_rules_dir); [ -d "$_grp_d" ] || return 0
    rm -f "$_grp_d/local-direct.tsv" "$_grp_d/local-proxy.tsv" "$_grp_d/remote-direct.tsv" "$_grp_d/remote-proxy.tsv" "$(guard_rules_config)"
    while IFS=' ' read -r _ _ _grp_n; do [ -n "$_grp_n" ] && rm -f "$_grp_d/providers/$_grp_n"; done <<EOF
$(guard_overlay_provider_specs)
EOF
    for _grp_sc in direct proxy; do
        [ -d "$_grp_d/sources/$_grp_sc" ] && find "$_grp_d/sources/$_grp_sc" -type f -name '*.tsv' -exec rm -f {} + 2>/dev/null || true
        rmdir "$_grp_d/sources/$_grp_sc" 2>/dev/null || true
    done
    find "$_grp_d" -type d -name 'shlib.*' -prune -exec rm -rf {} + 2>/dev/null || true
    rmdir "$_grp_d/providers" "$_grp_d/sources" "$_grp_d" 2>/dev/null || true
}

guard_cmd_rules() {
    _grcmd=${1:-}; [ -n "$_grcmd" ] || { guard_rules_error "usage: rules add-direct|add-proxy|list|remove-direct|remove-proxy|sync ..."; return 2; }; shift
    case $_grcmd in
        add-direct) [ "$#" -eq 1 ] || return 2; guard_rules_local_mutate direct add "$1" ;;
        add-proxy) [ "$#" -eq 1 ] || return 2; guard_rules_local_mutate proxy add "$1" ;;
        remove-direct) [ "$#" -eq 1 ] || return 2; guard_rules_local_mutate direct remove "$1" ;;
        remove-proxy) [ "$#" -eq 1 ] || return 2; guard_rules_local_mutate proxy remove "$1" ;;
        list)
            [ "$#" -le 1 ] || return 2; _grl_arg=${1:-}
            if guard_rules_local_has_entries "$_grl_arg"; then guard_rules_list_local "$_grl_arg"
            else case $_grl_arg in direct|proxy) printf 'No staged %s rules.\n' "$_grl_arg" ;; '') printf '%s\n' 'No staged custom rules.' ;; *) return 2 ;; esac; fi
            ;;
        activate) guard_overlay_activate "$@" ;; deactivate) guard_overlay_deactivate "$@" ;; apply-overlay) guard_overlay_apply_config "$@" ;;
        init) [ "$#" -eq 0 ] || return 2; guard_rules_init ;;
        sync)
            _grsc=${1:-}; [ -n "$_grsc" ] || return 2; shift
            case $_grsc in
                add-direct) [ "$#" -eq 1 ] || return 2; guard_rules_config_mutate direct add "$1" ;;
                add-proxy) [ "$#" -eq 1 ] || return 2; guard_rules_config_mutate proxy add "$1" ;;
                remove-direct) [ "$#" -eq 1 ] || return 2; guard_rules_config_mutate direct remove "$1" ;;
                remove-proxy) [ "$#" -eq 1 ] || return 2; guard_rules_config_mutate proxy remove "$1" ;;
                list) [ "$#" -le 1 ] || return 2; guard_rules_sync_list "${1:-}" ;;
                run) [ "$#" -eq 0 ] || return 2; guard_rules_sync_run ;;
                watch) [ "$#" -eq 0 ] || return 2; guard_rules_sync_watch ;;
                *) guard_rules_error "unknown rules sync command: $_grsc"; return 2 ;;
            esac
            ;;
        *) guard_rules_error "unknown rules command: $_grcmd"; return 2 ;;
    esac
}
# END MODULE: guard-rules

# BEGIN MODULE: nft
# nftables helpers that only touch objects owned by a caller-supplied prefix.
# Prefix: nft_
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
# END MODULE: nft

# BEGIN MODULE: guard-migration
# Remove stale project-owned nft/dnsmasq artifacts from apply_ai_failclosed.sh.
# Prefix: guard_migrate_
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
# END MODULE: guard-migration

# BEGIN MODULE: service
# OpenWrt init.d observation helpers. Lifecycle mutation requires --mutate.
# Prefix: svc_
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
# END MODULE: service

# BEGIN MODULE: uci
# Thin UCI wrappers with package preload cache. Failures are never hidden.
# Prefix: uci_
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
# END MODULE: uci

# BEGIN MODULE: guard-dns
# DNS backend detection. Never starts, enables, or restarts dnsmasq.
# Prefix: guard_dns_
_GUARD_DNS_NAMES="adguardhome AdGuardHome adguard-home"
_GUARD_DNS_MSQ_PORT=53

guard_dns_agh_name() {
    for _gda_c in $_GUARD_DNS_NAMES; do
        svc_exists "$_gda_c" && { printf '%s\n' "$_gda_c"; return 0; }
    done
    return 1
}

_guard_dns_read_port() {
    _GUARD_DNS_MSQ_PORT=
    if command -v uci_get_var >/dev/null 2>&1; then
        uci_get_var _GUARD_DNS_MSQ_PORT 'dhcp.@dnsmasq[0].port' "" 2>/dev/null || _GUARD_DNS_MSQ_PORT=
        [ -n "$_GUARD_DNS_MSQ_PORT" ] || uci_get_var _GUARD_DNS_MSQ_PORT dhcp.dnsmasq.port "" 2>/dev/null || _GUARD_DNS_MSQ_PORT=
    elif command -v uci >/dev/null 2>&1; then
        _GUARD_DNS_MSQ_PORT=$(uci_get_default 'dhcp.@dnsmasq[0].port' "" 2>/dev/null) || _GUARD_DNS_MSQ_PORT=
        [ -n "$_GUARD_DNS_MSQ_PORT" ] || _GUARD_DNS_MSQ_PORT=$(uci_get_default dhcp.dnsmasq.port "" 2>/dev/null) || _GUARD_DNS_MSQ_PORT=
    fi
    _GUARD_DNS_MSQ_PORT=${_GUARD_DNS_MSQ_PORT:-53}
}

guard_dns_dnsmasq_port() { _guard_dns_read_port; printf '%s\n' "$_GUARD_DNS_MSQ_PORT"; }

guard_dns_domain_set_backend() {
    _gdd_be=${1:-}
    [ -n "$_gdd_be" ] || _gdd_be=$(guard_dns_backend)
    # adguardhome resolver-sync is not implemented; do not claim dest-set protection.
    [ "$_gdd_be" = dnsmasq ] && printf 'dnsmasq-nftset\n' || printf 'unavailable\n'
}

guard_dns_detect() {
    _GUARD_DNS_AGH_ENABLED=0; _GUARD_DNS_AGH_RUNNING=0
    _GUARD_DNS_MSQ_ENABLED=0; _GUARD_DNS_MSQ_RUNNING=0
    if _gdd_agh=$(guard_dns_agh_name 2>/dev/null); then
        svc_enabled "$_gdd_agh" && _GUARD_DNS_AGH_ENABLED=1
        svc_running "$_gdd_agh" && _GUARD_DNS_AGH_RUNNING=1
    fi
    if svc_exists dnsmasq; then
        svc_enabled dnsmasq && _GUARD_DNS_MSQ_ENABLED=1
        svc_running dnsmasq && _GUARD_DNS_MSQ_RUNNING=1
    fi
    if [ "$_GUARD_DNS_AGH_ENABLED" = 1 ] && [ "$_GUARD_DNS_AGH_RUNNING" = 1 ]; then
        _GUARD_DNS_BACKEND=adguardhome
    elif [ "$_GUARD_DNS_MSQ_ENABLED" = 1 ] && [ "$_GUARD_DNS_MSQ_RUNNING" = 1 ]; then
        _guard_dns_read_port
        [ "$_GUARD_DNS_MSQ_PORT" != 0 ] && _GUARD_DNS_BACKEND=dnsmasq || _GUARD_DNS_BACKEND=none
    else
        _GUARD_DNS_BACKEND=none
    fi
    [ "$_GUARD_DNS_BACKEND" = dnsmasq ] && _GUARD_DNS_DOMAIN_SET=dnsmasq-nftset || _GUARD_DNS_DOMAIN_SET=unavailable
}

guard_dns_backend() { guard_dns_detect; printf '%s\n' "$_GUARD_DNS_BACKEND"; }
# END MODULE: guard-dns

# BEGIN MODULE: guard-environment
# Read-only normalized environment model for openclash-guard.
# Prefix: guard_env_
_GUARD_OC_INSTALLED=0; _GUARD_OC_ENABLED=0; _GUARD_OC_RUNNING=0; _GUARD_OC_HEALTHY=0
_GUARD_DNS_BACKEND=none; _GUARD_DNS_MSQ_ENABLED=0; _GUARD_DNS_MSQ_RUNNING=0
_GUARD_DNS_AGH_ENABLED=0; _GUARD_DNS_AGH_RUNNING=0; _GUARD_DNS_DOMAIN_SET=unavailable
_GUARD_NET_IPV6=0; _GUARD_NET_DIRECT_REGION=; _GUARD_PROXY_HEALTHY=0; _GUARD_PROXY_REGION=
_GUARD_GAME_CLIENTS=0; _GUARD_GAME_CLIENT_ITEMS=; _GUARD_GAME_BLANKET=0
_GUARD_NFT_AVAILABLE=0; _GUARD_DEPENDENCY_FAILURE=0

_guard_env_dependency_failed() {
    _ged_svc=${GUARD_SERVICE_ID:-}; _ged_file=${GUARD_DEPENDENCY_STATUS_FILE:-}
    [ -n "$_ged_svc" ] && [ -f "$_ged_file" ] || return 1
    _ged_deps=$(json_keys "$_ged_file" "services.$_ged_svc.dependencies" 2>/dev/null) || return 1
    for _ged_d in $_ged_deps; do
        _ged_req=$(json_get "$_ged_file" "services.$_ged_svc.dependencies.$_ged_d.required" 2>/dev/null) || _ged_req=true
        [ "$_ged_req" = true ] || continue
        _ged_h=$(json_get "$_ged_file" "services.$_ged_svc.dependencies.$_ged_d.healthy" 2>/dev/null) || _ged_h=unknown
        _ged_c=$(json_get "$_ged_file" "services.$_ged_svc.dependencies.$_ged_d.routeCompatible" 2>/dev/null) || _ged_c=true
        { [ "$_ged_h" = false ] || [ "$_ged_c" = false ]; } && return 0
    done
    return 1
}

_guard_env_json_bool() { [ "$1" = 1 ] && printf 'true' || printf 'false'; }

_guard_json_esc_into() {
    case ${2-} in
        *[!A-Za-z0-9_./:@+=,-]*)
            if command -v json_escape >/dev/null 2>&1; then _gje_q=$(json_escape "$2"); _gje_q=${_gje_q#\"}; _gje_q=${_gje_q%\"}; eval "$1=\$_gje_q"
            else _gje_q=$(_guard_env_json_string "$2"); eval "$1=\$_gje_q"; fi
            ;;
        *) eval "$1=\${2-}" ;;
    esac
}

_guard_env_json_string() {
    case ${1-} in *[!A-Za-z0-9_./:@+=,-]*) ;; *) printf '%s' "${1-}"; return 0 ;; esac
    printf '%s' "$1" | awk 'BEGIN{ORS=""}{gsub(/\\/,"\\\\");gsub(/"/,"\\\"");gsub(/\t/,"\\t");print}'
}

_guard_env_oc_probe_healthy() {
    case ${GUARD_OPENCLASH_HEALTHY:-} in
        1|true|TRUE|yes|YES|on|ON) return 0 ;;
        0|false|FALSE|no|NO|off|OFF) return 1 ;;
    esac
    _gep_pidf=${GUARD_OPENCLASH_PID_FILE:-/tmp/etc/openclash/clash.pid}
    if [ -f "$_gep_pidf" ]; then
        _gep_pid=$(cat "$_gep_pidf" 2>/dev/null) || _gep_pid=
        case $_gep_pid in ''|*[!0-9]*) ;; *) kill -0 "$_gep_pid" 2>/dev/null && return 0 ;; esac
    fi
    for _gep_if in ${GUARD_OPENCLASH_TUN_IFACES:-utun Meta utun0}; do [ -e "/sys/class/net/$_gep_if" ] && return 0; done
    return 1
}

_guard_env_proxy_healthy() {
    case ${GUARD_PROXY_HEALTHY:-} in
        1|true|TRUE|yes|YES|on|ON) printf '1\n'; return 0 ;;
        0|false|FALSE|no|NO|off|OFF) printf '0\n'; return 0 ;;
    esac
    [ "$_GUARD_OC_HEALTHY" = 1 ] && printf '1\n' || printf '0\n'
}

guard_env_detect() {
    _GUARD_OC_INSTALLED=0; _GUARD_OC_ENABLED=0; _GUARD_OC_RUNNING=0; _GUARD_OC_HEALTHY=0
    if svc_exists openclash; then
        _GUARD_OC_INSTALLED=1
        svc_enabled openclash && _GUARD_OC_ENABLED=1
        svc_running openclash && _GUARD_OC_RUNNING=1
    fi
    [ "$_GUARD_OC_RUNNING" = 1 ] && _guard_env_oc_probe_healthy && _GUARD_OC_HEALTHY=1
    guard_dns_detect
    case ${GUARD_IPV6:-} in
        1|true|TRUE|yes|YES|on|ON) _GUARD_NET_IPV6=1 ;;
        0|false|FALSE|no|NO|off|OFF) _GUARD_NET_IPV6=0 ;;
        *) [ -s /proc/net/if_inet6 ] && _GUARD_NET_IPV6=1 || _GUARD_NET_IPV6=0 ;;
    esac
    if [ -n "${GUARD_DIRECT_REGION:-}" ]; then _GUARD_NET_DIRECT_REGION=$GUARD_DIRECT_REGION
    else _GUARD_NET_DIRECT_REGION=$(guard_geo_cached_country direct 2>/dev/null) || _GUARD_NET_DIRECT_REGION=; fi
    case ${GUARD_PROXY_HEALTHY:-} in
        1|true|TRUE|yes|YES|on|ON) _GUARD_PROXY_HEALTHY=1 ;;
        0|false|FALSE|no|NO|off|OFF) _GUARD_PROXY_HEALTHY=0 ;;
        *) _GUARD_PROXY_HEALTHY=$_GUARD_OC_HEALTHY ;;
    esac
    if [ -n "${GUARD_PROXY_REGION:-}" ]; then _GUARD_PROXY_REGION=$GUARD_PROXY_REGION
    elif [ -n "${GUARD_GEO_ROUTE:-}" ]; then _GUARD_PROXY_REGION=$(guard_geo_cached_country route "$GUARD_GEO_ROUTE" 2>/dev/null) || _GUARD_PROXY_REGION=
    else _GUARD_PROXY_REGION=; fi
    _GUARD_GAME_CLIENTS=0; _GUARD_GAME_CLIENT_ITEMS=; _GUARD_GAME_BLANKET=0
    if command -v uci >/dev/null 2>&1; then
        command -v uci_preload >/dev/null 2>&1 && uci_preload openclash_guard || true
        _ge_items=$(uci_get_list openclash_guard.udp.src_ip 2>/dev/null) || _ge_items=
        for _ge_i in $_ge_items; do
            [ -n "$_ge_i" ] || continue
            _GUARD_GAME_CLIENTS=$((_GUARD_GAME_CLIENTS + 1))
            _GUARD_GAME_CLIENT_ITEMS=${_GUARD_GAME_CLIENT_ITEMS:+${_GUARD_GAME_CLIENT_ITEMS} }$_ge_i
        done
        _GUARD_GAME_BLANKET=$(uci_get_bool openclash_guard.udp.blanket_udp_bypass 0 2>/dev/null) || _GUARD_GAME_BLANKET=0
    fi
    case ${GUARD_GAMING_BLANKET:-} in
        1|true|TRUE|yes|YES|on|ON) _GUARD_GAME_BLANKET=1 ;;
        0|false|FALSE|no|NO|off|OFF) _GUARD_GAME_BLANKET=0 ;;
    esac
    command -v nft >/dev/null 2>&1 && _GUARD_NFT_AVAILABLE=1 || _GUARD_NFT_AVAILABLE=0
    case ${GUARD_DEPENDENCY_FAILED:-} in 1|true|TRUE|yes|YES|on|ON) _GUARD_DEPENDENCY_FAILURE=1 ;; *) _GUARD_DEPENDENCY_FAILURE=0 ;; esac
    _guard_env_dependency_failed && _GUARD_DEPENDENCY_FAILURE=1 || true
}

guard_env_get() {
    case ${1:-} in
        openclash.installed) printf '%s\n' "$_GUARD_OC_INSTALLED" ;;
        openclash.enabled) printf '%s\n' "$_GUARD_OC_ENABLED" ;;
        openclash.running) printf '%s\n' "$_GUARD_OC_RUNNING" ;;
        openclash.healthy) printf '%s\n' "$_GUARD_OC_HEALTHY" ;;
        dns.backend) printf '%s\n' "$_GUARD_DNS_BACKEND" ;;
        dns.dnsmasqEnabled) printf '%s\n' "$_GUARD_DNS_MSQ_ENABLED" ;;
        dns.dnsmasqRunning) printf '%s\n' "$_GUARD_DNS_MSQ_RUNNING" ;;
        dns.adguardhomeEnabled) printf '%s\n' "$_GUARD_DNS_AGH_ENABLED" ;;
        dns.adguardhomeRunning) printf '%s\n' "$_GUARD_DNS_AGH_RUNNING" ;;
        dns.domainSetBackend) printf '%s\n' "$_GUARD_DNS_DOMAIN_SET" ;;
        network.ipv6) printf '%s\n' "$_GUARD_NET_IPV6" ;;
        network.directRegion) printf '%s\n' "$_GUARD_NET_DIRECT_REGION" ;;
        network.directRegionReason) printf '%s\n' "${_GUARD_PREFLIGHT_DIRECT_REASON:-}" ;;
        proxy.healthy) printf '%s\n' "$_GUARD_PROXY_HEALTHY" ;;
        proxy.region) printf '%s\n' "$_GUARD_PROXY_REGION" ;;
        proxy.regionReason) printf '%s\n' "${_GUARD_PREFLIGHT_PROXY_REASON:-}" ;;
        proxy.route) printf '%s\n' "${_GUARD_GEO_ROUTE:-}" ;;
        gaming.clients.count) printf '%s\n' "$_GUARD_GAME_CLIENTS" ;;
        gaming.clients.items) printf '%s\n' "$_GUARD_GAME_CLIENT_ITEMS" ;;
        gaming.blanketUdpBypassDetected) printf '%s\n' "$_GUARD_GAME_BLANKET" ;;
        nft.available) printf '%s\n' "$_GUARD_NFT_AVAILABLE" ;;
        dependency.requiredFailure) printf '%s\n' "$_GUARD_DEPENDENCY_FAILURE" ;;
        *) printf '%s\n' "guard_env_get: unknown key: ${1:-}" >&2; return 2 ;;
    esac
}

guard_env_json() {
    [ "$_GUARD_DEPENDENCY_FAILURE" = 1 ] && _b_df=true || _b_df=false
    [ "$_GUARD_OC_INSTALLED" = 1 ] && _b_oi=true || _b_oi=false
    [ "$_GUARD_OC_ENABLED" = 1 ] && _b_oe=true || _b_oe=false
    [ "$_GUARD_OC_RUNNING" = 1 ] && _b_or=true || _b_or=false
    [ "$_GUARD_OC_HEALTHY" = 1 ] && _b_oh=true || _b_oh=false
    [ "$_GUARD_DNS_MSQ_ENABLED" = 1 ] && _b_dme=true || _b_dme=false
    [ "$_GUARD_DNS_MSQ_RUNNING" = 1 ] && _b_dmr=true || _b_dmr=false
    [ "$_GUARD_DNS_AGH_ENABLED" = 1 ] && _b_dae=true || _b_dae=false
    [ "$_GUARD_DNS_AGH_RUNNING" = 1 ] && _b_dar=true || _b_dar=false
    [ "$_GUARD_NET_IPV6" = 1 ] && _b_v6=true || _b_v6=false
    [ "$_GUARD_PROXY_HEALTHY" = 1 ] && _b_ph=true || _b_ph=false
    [ "$_GUARD_GAME_BLANKET" = 1 ] && _b_gb=true || _b_gb=false
    [ "$_GUARD_NFT_AVAILABLE" = 1 ] && _b_na=true || _b_na=false
    _guard_json_esc_into _s_dbe "$_GUARD_DNS_BACKEND"; _guard_json_esc_into _s_dds "$_GUARD_DNS_DOMAIN_SET"
    _guard_json_esc_into _s_ndr "$_GUARD_NET_DIRECT_REGION"; _guard_json_esc_into _s_ndrr "${_GUARD_PREFLIGHT_DIRECT_REASON:-}"
    _guard_json_esc_into _s_pr "$_GUARD_PROXY_REGION"; _guard_json_esc_into _s_prr "${_GUARD_PREFLIGHT_PROXY_REASON:-}"
    _guard_json_esc_into _s_prt "${_GUARD_GEO_ROUTE:-}"
    _ji_arr='['; _ji_f=1
    for _ji in $_GUARD_GAME_CLIENT_ITEMS; do
        [ -n "$_ji" ] || continue
        _guard_json_esc_into _ji_e "$_ji"
        [ "$_ji_f" = 1 ] && _ji_f=0 || _ji_arr="${_ji_arr},"
        _ji_arr="${_ji_arr}\"${_ji_e}\""
    done
    _ji_arr="${_ji_arr}]"
    printf '{"dependency":{"requiredFailure":%s},"openclash":{"installed":%s,"enabled":%s,"running":%s,"healthy":%s},"dns":{"backend":"%s","dnsmasqEnabled":%s,"dnsmasqRunning":%s,"adguardhomeEnabled":%s,"adguardhomeRunning":%s,"domainSetBackend":"%s"},"network":{"ipv6":%s,"directRegion":"%s","directRegionReason":"%s"},"proxy":{"healthy":%s,"region":"%s","regionReason":"%s","route":"%s"},"gaming":{"clients":{"count":%s,"items":%s},"blanketUdpBypassDetected":%s},"nft":{"available":%s}}\n' \
        "$_b_df" "$_b_oi" "$_b_oe" "$_b_or" "$_b_oh" "$_s_dbe" "$_b_dme" "$_b_dmr" "$_b_dae" "$_b_dar" "$_s_dds" \
        "$_b_v6" "$_s_ndr" "$_s_ndrr" "$_b_ph" "$_s_pr" "$_s_prr" "$_s_prt" "$_GUARD_GAME_CLIENTS" "$_ji_arr" "$_b_gb" "$_b_na"
}
# END MODULE: guard-environment

# BEGIN MODULE: guard-killswitch
# Persistent inet table independent of disposable OpenClash/fw4 chains.
# Prefix: guard_kill_
_GUARD_UCI_ENABLED=1; _GUARD_UCI_MODE=auto; _GUARD_UCI_KILL_SWITCH=1; _GUARD_UCI_DNS_KILL_SWITCH=0
_GUARD_NFT_TABLE_EXISTS=0

_guard_kill_validate_env() {
    case ${_GUARD_NFT_FAMILY:-} in inet|ip|ip6) ;; *) printf '%s\n' "guard_kill: invalid nft family: ${_GUARD_NFT_FAMILY:-}" >&2; return 2 ;; esac
    case ${_GUARD_NFT_TABLE:-} in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) printf '%s\n' "guard_kill: invalid nft table: ${_GUARD_NFT_TABLE:-}" >&2; return 2 ;; esac
    case ${_GUARD_NFT_PREFIX:-} in ''|*[!A-Za-z0-9_.:-]*) printf '%s\n' "guard_kill: invalid nft comment prefix: ${_GUARD_NFT_PREFIX:-}" >&2; return 2 ;; esac
}

_guard_kill_comment() { printf '%s:%s' "$_GUARD_NFT_PREFIX" "$1"; }

_guard_kill_uci_bool() {
    if command -v uci_get_var >/dev/null 2>&1; then
        uci_get_var _gkub "$1" "$2" 2>/dev/null || _gkub=$2
        case $_gkub in
            1|true|TRUE|True|yes|YES|on|ON|enabled|ENABLED) printf '1' ;;
            0|false|FALSE|False|no|NO|off|OFF|disabled|DISABLED|'') printf '0' ;;
            *) printf '%s\n' "uci: invalid bool for $1: $_gkub" >&2; printf '%s' "$2" ;;
        esac
    else
        uci_get_bool "$1" "$2" 2>/dev/null || printf '%s' "$2"
    fi
}

guard_kill_read_uci() {
    _GUARD_UCI_ENABLED=1; _GUARD_UCI_MODE=auto; _GUARD_UCI_KILL_SWITCH=1; _GUARD_UCI_DNS_KILL_SWITCH=0
    command -v uci >/dev/null 2>&1 || return 0
    _GUARD_UCI_ENABLED=$(_guard_kill_uci_bool openclash_guard.main.enabled 1)
    _GUARD_UCI_KILL_SWITCH=$(_guard_kill_uci_bool openclash_guard.main.kill_switch 1)
    _GUARD_UCI_DNS_KILL_SWITCH=$(_guard_kill_uci_bool openclash_guard.main.dns_kill_switch 0)
    if command -v uci_get_var >/dev/null 2>&1; then
        uci_get_var _GUARD_UCI_MODE openclash_guard.main.mode auto 2>/dev/null || _GUARD_UCI_MODE=auto
    else
        _GUARD_UCI_MODE=$(uci_get_default openclash_guard.main.mode auto 2>/dev/null) || _GUARD_UCI_MODE=auto
    fi
}

_guard_kill_add_set() {
    printf 'add set %s %s %s { type %s;%s comment "%s:%s"; }\n' \
        "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" "$1" "$2" "${4:+ flags ${4};}" "$_GUARD_NFT_PREFIX" "$3"
}

_guard_kill_add_elements() {
    _gka_n=$1; shift; _gka_csv=
    for _gka_i in "$@"; do [ -n "$_gka_i" ] && _gka_csv=${_gka_csv:+${_gka_csv}, }${_gka_i}; done
    [ -z "$_gka_csv" ] || printf 'add element %s %s %s { %s }\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" "$_gka_n" "$_gka_csv"
}

_guard_kill_add_rule() {
    printf 'add rule %s %s %s %s comment "%s:%s"\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" "$1" "$2" "$_GUARD_NFT_PREFIX" "$3"
}

guard_kill_delete_table() {
    _guard_kill_validate_env || return $?
    [ "$_GUARD_NFT_AVAILABLE" = 1 ] || return 0
    command -v guard_dataplane_remove >/dev/null 2>&1 && { guard_dataplane_remove || return $?; }
    nft_table_exists "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" && nft_delete_table "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" || true
}

guard_kill_render() {
    _guard_kill_validate_env || return $?
    [ "${_GUARD_NFT_TABLE_EXISTS:-0}" = 1 ] && printf 'flush table %s %s\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" || \
        printf 'add table %s %s\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE"
    _guard_kill_add_set lan_rfc1918 ipv4_addr lan interval
    _guard_kill_add_elements lan_rfc1918 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16
    _guard_kill_add_set protected_udp inet_service protected-udp
    _gku_p=$(json_list "$_GUARD_POLICY_FILE" gaming.protectedUdpPorts 2>/dev/null) || _gku_p=
    case " $_gku_p " in *" 443 "*) ;; *) _gku_p="$_gku_p 443" ;; esac
    _guard_kill_add_elements protected_udp $_gku_p
    printf 'add chain %s %s input { type filter hook input priority -150; policy accept; }\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE"
    printf 'add chain %s %s forward { type filter hook forward priority -150; policy accept; }\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE"
    _guard_kill_add_rule input 'ct state established,related accept' est-in
    [ "$_GUARD_UCI_DNS_KILL_SWITCH" = 1 ] && {
        _guard_kill_add_rule input 'iifname != "lo" udp dport 53 reject' dns-ks
        _guard_kill_add_rule input 'iifname != "lo" tcp dport 53 reject' dns-ks-tcp
    }
    _guard_kill_add_rule forward 'ct state established,related accept' est
    _guard_kill_add_rule forward 'iifname "lo" accept' lo
    _guard_kill_add_rule forward 'udp dport { 67, 68 } accept' dhcp
    _guard_kill_add_rule forward 'ip daddr @lan_rfc1918 accept' lan-dst
    _guard_kill_add_rule forward 'udp dport @protected_udp reject' protected-udp
}

_guard_kill_openclash_tunnel_mark() {
    _f=${GUARD_OPENCLASH_NFT_FAMILY:-inet}; _t=${GUARD_OPENCLASH_NFT_TABLE:-fw4}; _c=${GUARD_OPENCLASH_MANGLE_CHAIN:-openclash_mangle}
    case $_f in inet|ip|ip6) ;; *) return 1 ;; esac
    case $_t in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) return 1 ;; esac
    case $_c in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) return 1 ;; esac
    if command -v nft_list_chain >/dev/null 2>&1; then _l=$(nft_list_chain "$_f" "$_t" "$_c" 2>/dev/null) || return 1
    else _l=$(nft -a list chain "$_f" "$_t" "$_c" 2>/dev/null) || return 1; fi
    printf '%s\n' "$_l" | awk '
        ($0 ~ /ip protocol udp/ || $0 ~ /meta l4proto udp/) && $0 ~ /meta mark set 0x[0-9A-Fa-f]+/ && \
        $0 !~ /saddr|daddr|sport|dport|iifname|oifname/ {
            if (match($0, /meta mark set 0x[0-9A-Fa-f]+/)) {
                h = tolower(substr($0, RSTART + 14, RLENGTH - 14)); sub(/^0x/, "", h)
                if (h ~ /^[0-9a-f]+$/ && length(h) <= 8) { sub(/^0+/, "", h); seen["0x" (h == "" ? "0" : h)] = 1 }
            }
        }
        END { c = 0; for (v in seen) { c++; r = v }; if (c == 1) print r }
    '
}

_guard_kill_openclash_tunnel_ifaces() {
    command -v ip >/dev/null 2>&1 || return 1
    _gki_seen=' '; _gki_f=0
    for _gki_i in ${GUARD_OPENCLASH_TUN_IFACES:-utun Meta utun0}; do
        case $_gki_i in ''|*[!A-Za-z0-9_.:@-]*) continue ;; esac
        case $_gki_seen in *" $_gki_i "*) continue ;; esac
        ip link show dev "$_gki_i" >/dev/null 2>&1 || continue
        printf '%s\n' "$_gki_i"; _gki_seen="$_gki_seen$_gki_i "; _gki_f=1
    done
    [ "$_gki_f" = 1 ]
}

guard_kill_render_tunnel_egress() {
    [ "${_GUARD_OC_HEALTHY:-0}" = 1 ] && [ "${_GUARD_NFT_AVAILABLE:-0}" = 1 ] || return 0
    _gke_m=$(_guard_kill_openclash_tunnel_mark) && [ -n "$_gke_m" ] || return 0
    _gke_ifs=$(_guard_kill_openclash_tunnel_ifaces) || return 0
    for _gke_if in $_gke_ifs; do _guard_kill_add_rule forward "meta mark $_gke_m oifname \"$_gke_if\" accept" tunnel-egress; done
}

guard_kill_render_final() {
    [ "$_GUARD_POLICY_ENFORCEMENT" = reject ] || return 0
    guard_kill_render_tunnel_egress
    _guard_kill_add_rule forward reject kill-switch
}

guard_kill_apply_batch() {
    [ -n "${1:-}" ] && [ -f "$1" ] || { printf '%s\n' "guard_kill_apply_batch: missing batch" >&2; return 2; }
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && { cat "$1"; return 0; }
    [ "$_GUARD_NFT_AVAILABLE" = 1 ] || { printf '%s\n' "guard_kill: nft not available" >&2; return 1; }
    nft_apply_batch "$1"
}
# END MODULE: guard-killswitch

# BEGIN MODULE: guard-dataplane
# Guard-owned OpenClash gaming dataplane reconciliation.
# Prefix: guard_dataplane_
_GUARD_DATAPLANE_FAMILY=${GUARD_OPENCLASH_NFT_FAMILY:-inet}
_GUARD_DATAPLANE_TABLE=${GUARD_OPENCLASH_NFT_TABLE:-fw4}
_GUARD_DATAPLANE_TARGET_CHAIN=${GUARD_OPENCLASH_MANGLE_CHAIN:-openclash_mangle}
_GUARD_DATAPLANE_CHAIN=${GUARD_DATAPLANE_CHAIN:-openclash_guard_gaming_direct}
_GUARD_DATAPLANE_SET_PREFIX=${GUARD_DATAPLANE_SET_PREFIX:-openclash_guard_gaming_}
_GUARD_DATAPLANE_COMMENT_PREFIX=${GUARD_DATAPLANE_COMMENT_PREFIX:-openclash-guard:gaming-direct}
_GUARD_DATAPLANE_CAPABILITY_MARK=${GUARD_DATAPLANE_CAPABILITY_MARK:-0x40000000}
_GUARD_DATAPLANE_READY=0; _GUARD_DATAPLANE_TABLE_EXISTS=0; _GUARD_DATAPLANE_TARGET_EXISTS=0; _GUARD_DATAPLANE_CHAIN_EXISTS=0
_GUARD_DATAPLANE_SRC_SET_EXISTS=0; _GUARD_DATAPLANE_SPORT_SET_EXISTS=0; _GUARD_DATAPLANE_DPORT_SET_EXISTS=0
_GUARD_DATAPLANE_DST_SET_EXISTS=0; _GUARD_DATAPLANE_PROTECTED_SET_EXISTS=0
_GUARD_DATAPLANE_TARGET_HANDLE=; _GUARD_DATAPLANE_OLD_JUMP_HANDLES=; _GUARD_DATAPLANE_DIRECT_IFACE=
_GUARD_DATAPLANE_SRCS=; _GUARD_DATAPLANE_SOURCE_PORTS=; _GUARD_DATAPLANE_DESTINATION_PORTS=
_GUARD_DATAPLANE_DESTINATION_CIDRS=; _GUARD_DATAPLANE_PROTECTED_PORTS=

_guard_dataplane_validate_env() {
    case ${_GUARD_DATAPLANE_FAMILY:-} in inet|ip|ip6) ;; *) printf '%s\n' "guard_dataplane: invalid nft family: ${_GUARD_DATAPLANE_FAMILY:-}" >&2; return 2 ;; esac
    case ${_GUARD_DATAPLANE_TABLE:-} in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) printf '%s\n' "guard_dataplane: invalid nft table: ${_GUARD_DATAPLANE_TABLE:-}" >&2; return 2 ;; esac
    case ${_GUARD_DATAPLANE_TARGET_CHAIN:-} in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) printf '%s\n' "guard_dataplane: invalid mangle chain: ${_GUARD_DATAPLANE_TARGET_CHAIN:-}" >&2; return 2 ;; esac
    case ${_GUARD_DATAPLANE_CHAIN:-} in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) printf '%s\n' "guard_dataplane: invalid dataplane chain: ${_GUARD_DATAPLANE_CHAIN:-}" >&2; return 2 ;; esac
    case ${_GUARD_DATAPLANE_SET_PREFIX:-} in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) printf '%s\n' "guard_dataplane: invalid set prefix: ${_GUARD_DATAPLANE_SET_PREFIX:-}" >&2; return 2 ;; esac
    case ${_GUARD_DATAPLANE_COMMENT_PREFIX:-} in ''|*[!A-Za-z0-9_.:-]*) printf '%s\n' "guard_dataplane: invalid comment prefix: ${_GUARD_DATAPLANE_COMMENT_PREFIX:-}" >&2; return 2 ;; esac
}

guard_dataplane_capability_mark() {
    case $_GUARD_DATAPLANE_CAPABILITY_MARK in
        0x[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]) [ "$_GUARD_DATAPLANE_CAPABILITY_MARK" != 0x00000000 ] || return 1 ;;
        *) return 1 ;;
    esac
    printf '%s\n' "$_GUARD_DATAPLANE_CAPABILITY_MARK"
}

_guard_dp_uci_get() {
    if command -v uci_get_var >/dev/null 2>&1; then uci_get_var _gdpv "$1" "" 2>/dev/null || _gdpv=; printf '%s\n' "$_gdpv"
    elif command -v uci_get_default >/dev/null 2>&1; then uci_get_default "$1" "" 2>/dev/null || true
    elif command -v uci >/dev/null 2>&1; then uci -q get "$1" 2>/dev/null || true; fi
}

guard_dataplane_resolve_direct_iface() {
    _gd_if=${GUARD_DIRECT_WAN_IFACE:-}
    [ -n "$_gd_if" ] || _gd_if=$(_guard_dp_uci_get openclash_guard.udp.direct_iface)
    if [ -z "$_gd_if" ] && command -v ubus >/dev/null 2>&1 && command -v jsonfilter >/dev/null 2>&1; then
        _gd_st=$(ubus call network.interface.wan status 2>/dev/null) || _gd_st=
        [ -n "$_gd_st" ] && _gd_if=$(jsonfilter -s "$_gd_st" -e '@.l3_device' 2>/dev/null) || _gd_if=
    fi
    if [ -z "$_gd_if" ]; then
        _gd_if=$(_guard_dp_uci_get network.wan.device)
        if [ -z "$_gd_if" ]; then _gd_if=$(_guard_dp_uci_get network.wan.ifname); set -- $_gd_if; _gd_if=${1:-}; fi
    fi
    if [ -z "$_gd_if" ] && command -v ip >/dev/null 2>&1; then
        _gd_if=$(ip -4 route show default 2>/dev/null | awk '$1=="default"{for(i=1;i<=NF;i++)if($i=="dev"&&i+1<=NF){print $(i+1);exit}}') || _gd_if=
    fi
    case ${_gd_if:-} in ''|*[!A-Za-z0-9_.:@-]*) return 1 ;; esac
    ! command -v ip >/dev/null 2>&1 || ip link show dev "$_gd_if" >/dev/null 2>&1 || return 1
    printf '%s\n' "$_gd_if"
}

guard_dataplane_find_target_handle() {
    _guard_dataplane_validate_env || return $?
    _gd_list=$(nft_list_chain "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" 2>/dev/null) || return 1
    _gd_h=$(printf '%s\n' "$_gd_list" | _GUARD_DP_ANCHOR="${GUARD_OPENCLASH_UDP_ANCHOR:-jump openclash_upnp}" awk '
        BEGIN { anchor = ENVIRON["_GUARD_DP_ANCHOR"] }
        ($0 ~ /ip protocol udp/ || $0 ~ /meta l4proto udp/) && $0 !~ /saddr|daddr|sport|dport|iifname|oifname/ {
            if (match($0, /# handle [0-9]+/)) {
                v = substr($0, RSTART + 9); gsub(/[^0-9].*/, "", v)
                if (v != "") {
                    if (h1 == "" && index($0, anchor)) h1 = v
                    if (h2 == "" && /meta l4proto udp/ && /meta mark set/) h2 = v
                }
            }
        }
        END { print (h1 != "" ? h1 : h2) }
    ')
    [ -n "$_gd_h" ] || return 1
    printf '%s\n' "$_gd_h"
}

_guard_dataplane_capture_owned_state() {
    [ "$_GUARD_DATAPLANE_TABLE_EXISTS" = 1 ] || return 0
    _gd_p=$_GUARD_DATAPLANE_SET_PREFIX
    if _gd_l=$(nft_list_table "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" 2>/dev/null) && [ -n "$_gd_l" ]; then
        _gd_sum=$(printf '%s\n' "$_gd_l" | \
            _GD_TC="$_GUARD_DATAPLANE_TARGET_CHAIN" _GD_GC="$_GUARD_DATAPLANE_CHAIN" \
            _GD_SP="$_gd_p" _GD_CP="$_GUARD_DATAPLANE_COMMENT_PREFIX" awk '
                BEGIN {
                    tc=ENVIRON["_GD_TC"]; gc=ENVIRON["_GD_GC"]; sp=ENVIRON["_GD_SP"]; cp=ENVIRON["_GD_CP"]
                    te=0; ce=0; se=0; spe=0; dpe=0; dse=0; pe=0; intg=0; hs=""
                }
                $1 == "set" {
                    n=$2; gsub(/\{/,"",n)
                    if (n==sp"src") se=1; else if (n==sp"sport") spe=1; else if (n==sp"dport") dpe=1
                    else if (n==sp"dst") dse=1; else if (n==sp"protected") pe=1; next
                }
                $1 == "chain" { n=$2; gsub(/\{/,"",n); if (n==tc) { te=1; intg=1 } else { if (n==gc) ce=1; intg=0 }; next }
                intg && /^[[:space:]]*\}[[:space:]]*$/ { intg=0; next }
                intg && index($0, "comment \"" cp) > 0 {
                    h=""
                    if (match($0, /# handle [0-9]+/)) { h=substr($0, RSTART+9); gsub(/[^0-9].*/,"",h) }
                    else if (match($0, /handle [0-9]+/)) { h=substr($0, RSTART+7); gsub(/[^0-9].*/,"",h) }
                    if (h != "") hs = (hs=="" ? h : hs " " h)
                }
                END { print te "\t" ce "\t" se "\t" spe "\t" dpe "\t" dse "\t" pe "\t" hs }
            ') || return 0
        _gd_t=$(printf '\t')
        IFS="$_gd_t" read -r _GUARD_DATAPLANE_TARGET_EXISTS _GUARD_DATAPLANE_CHAIN_EXISTS \
            _GUARD_DATAPLANE_SRC_SET_EXISTS _GUARD_DATAPLANE_SPORT_SET_EXISTS \
            _GUARD_DATAPLANE_DPORT_SET_EXISTS _GUARD_DATAPLANE_DST_SET_EXISTS \
            _GUARD_DATAPLANE_PROTECTED_SET_EXISTS _GUARD_DATAPLANE_OLD_JUMP_HANDLES <<EOF
$_gd_sum
EOF
        return 0
    fi
    nft_chain_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" && _GUARD_DATAPLANE_TARGET_EXISTS=1
    nft_chain_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_CHAIN" && _GUARD_DATAPLANE_CHAIN_EXISTS=1
    nft_set_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "${_gd_p}src" && _GUARD_DATAPLANE_SRC_SET_EXISTS=1
    nft_set_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "${_gd_p}sport" && _GUARD_DATAPLANE_SPORT_SET_EXISTS=1
    nft_set_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "${_gd_p}dport" && _GUARD_DATAPLANE_DPORT_SET_EXISTS=1
    nft_set_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "${_gd_p}dst" && _GUARD_DATAPLANE_DST_SET_EXISTS=1
    nft_set_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "${_gd_p}protected" && _GUARD_DATAPLANE_PROTECTED_SET_EXISTS=1
    [ "$_GUARD_DATAPLANE_TARGET_EXISTS" = 1 ] && _GUARD_DATAPLANE_OLD_JUMP_HANDLES=$(
        nft_rule_handles_by_comment "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" "$_GUARD_DATAPLANE_COMMENT_PREFIX" 2>/dev/null || true
    )
}

guard_dataplane_prepare() {
    _GUARD_DATAPLANE_READY=0; _GUARD_DATAPLANE_TABLE_EXISTS=0; _GUARD_DATAPLANE_TARGET_EXISTS=0; _GUARD_DATAPLANE_CHAIN_EXISTS=0
    _GUARD_DATAPLANE_SRC_SET_EXISTS=0; _GUARD_DATAPLANE_SPORT_SET_EXISTS=0; _GUARD_DATAPLANE_DPORT_SET_EXISTS=0
    _GUARD_DATAPLANE_DST_SET_EXISTS=0; _GUARD_DATAPLANE_PROTECTED_SET_EXISTS=0
    _GUARD_DATAPLANE_TARGET_HANDLE=; _GUARD_DATAPLANE_OLD_JUMP_HANDLES=; _GUARD_DATAPLANE_DIRECT_IFACE=
    _guard_dataplane_validate_env || return $?
    _GUARD_DATAPLANE_SRCS=${1:-}; _GUARD_DATAPLANE_SOURCE_PORTS=${2:-}; _GUARD_DATAPLANE_DESTINATION_PORTS=${3:-}
    _GUARD_DATAPLANE_DESTINATION_CIDRS=${4:-}; _GUARD_DATAPLANE_PROTECTED_PORTS=${5:-}
    nft_table_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" || return 0
    _GUARD_DATAPLANE_TABLE_EXISTS=1
    _guard_dataplane_capture_owned_state
    [ "${_GUARD_OC_HEALTHY:-0}" = 1 ] && [ -n "$_GUARD_DATAPLANE_SRCS" ] || return 0
    { [ -n "$_GUARD_DATAPLANE_SOURCE_PORTS" ] || [ -n "$_GUARD_DATAPLANE_DESTINATION_PORTS" ]; } && [ -n "$_GUARD_DATAPLANE_PROTECTED_PORTS" ] || return 0
    guard_dataplane_capability_mark >/dev/null 2>&1 && [ "$_GUARD_DATAPLANE_TARGET_EXISTS" = 1 ] || return 0
    _GUARD_DATAPLANE_DIRECT_IFACE=$(guard_dataplane_resolve_direct_iface 2>/dev/null) || _GUARD_DATAPLANE_DIRECT_IFACE=
    [ -n "$_GUARD_DATAPLANE_DIRECT_IFACE" ] || return 0
    _GUARD_DATAPLANE_TARGET_HANDLE=$(guard_dataplane_find_target_handle 2>/dev/null) || _GUARD_DATAPLANE_TARGET_HANDLE=
    [ -n "$_GUARD_DATAPLANE_TARGET_HANDLE" ] && _GUARD_DATAPLANE_READY=1 || true
}

guard_dataplane_ready() { [ "$_GUARD_DATAPLANE_READY" = 1 ]; }
guard_dataplane_direct_iface() { guard_dataplane_ready && printf '%s\n' "$_GUARD_DATAPLANE_DIRECT_IFACE"; }

_guard_dataplane_emit_set() {
    _gdes_n=$1; _gdes_t=$2; _gdes_ex=$3; _gdes_fl=${4:-}; shift 4
    if [ "$_gdes_ex" = 1 ]; then
        printf 'flush set %s %s %s\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gdes_n"
    else
        printf 'add set %s %s %s { type %s;%s comment "%s:set"; }\n' \
            "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gdes_n" "$_gdes_t" "${_gdes_fl:+ flags ${_gdes_fl};}" "$_GUARD_DATAPLANE_COMMENT_PREFIX"
    fi
    _gdes_csv=
    for _gdes_i in "$@"; do [ -n "$_gdes_i" ] && _gdes_csv=${_gdes_csv:+${_gdes_csv}, }${_gdes_i}; done
    [ -z "$_gdes_csv" ] || printf 'add element %s %s %s { %s }\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gdes_n" "$_gdes_csv"
}

guard_dataplane_render() {
    [ "$_GUARD_DATAPLANE_TABLE_EXISTS" = 1 ] || return 0
    _gd_p=$_GUARD_DATAPLANE_SET_PREFIX
    for _gd_h in $_GUARD_DATAPLANE_OLD_JUMP_HANDLES; do
        [ -n "$_gd_h" ] && printf 'delete rule %s %s %s handle %s\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" "$_gd_h"
    done
    if [ "$_GUARD_DATAPLANE_CHAIN_EXISTS" = 1 ]; then
        printf 'flush chain %s %s %s\ndelete chain %s %s %s\n' \
            "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_CHAIN" \
            "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_CHAIN"
    fi
    [ "$_GUARD_DATAPLANE_SRC_SET_EXISTS" = 1 ] && printf 'flush set %s %s %ssrc\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gd_p"
    [ "$_GUARD_DATAPLANE_SPORT_SET_EXISTS" = 1 ] && printf 'flush set %s %s %ssport\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gd_p"
    [ "$_GUARD_DATAPLANE_DPORT_SET_EXISTS" = 1 ] && printf 'flush set %s %s %sdport\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gd_p"
    [ "$_GUARD_DATAPLANE_DST_SET_EXISTS" = 1 ] && printf 'flush set %s %s %sdst\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gd_p"
    [ "$_GUARD_DATAPLANE_PROTECTED_SET_EXISTS" = 1 ] && printf 'flush set %s %s %sprotected\n' "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_gd_p"
    guard_dataplane_ready || return 0
    _guard_dataplane_emit_set "${_gd_p}src" ipv4_addr "$_GUARD_DATAPLANE_SRC_SET_EXISTS" interval $_GUARD_DATAPLANE_SRCS
    _guard_dataplane_emit_set "${_gd_p}protected" inet_service "$_GUARD_DATAPLANE_PROTECTED_SET_EXISTS" "" $_GUARD_DATAPLANE_PROTECTED_PORTS
    _gd_dm=
    if [ -n "$_GUARD_DATAPLANE_DESTINATION_CIDRS" ]; then
        _guard_dataplane_emit_set "${_gd_p}dst" ipv4_addr "$_GUARD_DATAPLANE_DST_SET_EXISTS" interval $_GUARD_DATAPLANE_DESTINATION_CIDRS
        _gd_dm="ip daddr @${_gd_p}dst "
    fi
    if [ -n "$_GUARD_DATAPLANE_SOURCE_PORTS" ]; then
        _guard_dataplane_emit_set "${_gd_p}sport" inet_service "$_GUARD_DATAPLANE_SPORT_SET_EXISTS" "" $_GUARD_DATAPLANE_SOURCE_PORTS
        _gd_cap=$(guard_dataplane_capability_mark) || return 1
        printf 'insert rule %s %s %s position %s meta mark 0 ip saddr @%ssrc %sudp dport != @%sprotected udp sport @%ssport meta mark set %s return comment "%s:source"\n' \
            "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" "$_GUARD_DATAPLANE_TARGET_HANDLE" \
            "$_gd_p" "$_gd_dm" "$_gd_p" "$_gd_p" "$_gd_cap" "$_GUARD_DATAPLANE_COMMENT_PREFIX"
    fi
    if [ -n "$_GUARD_DATAPLANE_DESTINATION_PORTS" ]; then
        _guard_dataplane_emit_set "${_gd_p}dport" inet_service "$_GUARD_DATAPLANE_DPORT_SET_EXISTS" "" $_GUARD_DATAPLANE_DESTINATION_PORTS
        _gd_cap=$(guard_dataplane_capability_mark) || return 1
        printf 'insert rule %s %s %s position %s meta mark 0 ip saddr @%ssrc %sudp dport != @%sprotected udp dport @%sdport meta mark set %s return comment "%s:destination"\n' \
            "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" "$_GUARD_DATAPLANE_TARGET_HANDLE" \
            "$_gd_p" "$_gd_dm" "$_gd_p" "$_gd_p" "$_gd_cap" "$_GUARD_DATAPLANE_COMMENT_PREFIX"
    fi
}

guard_dataplane_remove() {
    [ "${GUARD_DRY_RUN:-0}" != 1 ] && command -v nft >/dev/null 2>&1 || return 0
    _guard_dataplane_validate_env || return $?
    nft_table_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" || return 0
    if nft_chain_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN"; then
        nft_delete_rules_by_comment "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" "$_GUARD_DATAPLANE_COMMENT_PREFIX" || return $?
    fi
    if nft_chain_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_CHAIN"; then
        nft_delete_chain "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_CHAIN" || return $?
    fi
    for _gd_s in src sport dport dst protected; do
        nft_delete_owned_set "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "${_GUARD_DATAPLANE_SET_PREFIX}${_gd_s}" "$_GUARD_DATAPLANE_SET_PREFIX" || return $?
    done
}
# END MODULE: guard-dataplane

# BEGIN MODULE: guard-gaming
# Scoped gaming exceptions. Never saddr+any-UDP. Protected UDP ports are destination-only.
# Prefix: guard_game_
_GUARD_GAME_ENABLED=1

guard_game_read_uci() {
    _GUARD_GAME_ENABLED=1
    if command -v uci_get_var >/dev/null 2>&1; then
        uci_get_var _gge openclash_guard.udp.enabled 1 2>/dev/null || _gge=1
        case $_gge in
            1|true|TRUE|True|yes|YES|on|ON|enabled|ENABLED) _GUARD_GAME_ENABLED=1 ;;
            0|false|FALSE|False|no|NO|off|OFF|disabled|DISABLED|'') _GUARD_GAME_ENABLED=0 ;;
            *) printf '%s\n' "uci: invalid bool for openclash_guard.udp.enabled: $_gge" >&2; _GUARD_GAME_ENABLED=1 ;;
        esac
    elif command -v uci >/dev/null 2>&1; then
        _GUARD_GAME_ENABLED=$(uci_get_bool openclash_guard.udp.enabled 1 2>/dev/null) || _GUARD_GAME_ENABLED=1
    fi
}

guard_game_src_ips() {
    command -v uci >/dev/null 2>&1 || return 0
    if command -v uci_get_list >/dev/null 2>&1; then _ggs_r=$(uci_get_list openclash_guard.udp.src_ip 2>/dev/null || true)
    else _ggs_nl='
'; _ggs_r=$(uci -d "$_ggs_nl" -q get openclash_guard.udp.src_ip 2>/dev/null || true); fi
    [ -n "$_ggs_r" ] || return 0
    printf '%s\n' "$_ggs_r" | LC_ALL=C awk '
        function valid_cidr(t,    pr, oct, b, i, c, o) {
            c = split(t, pr, "/"); if (c < 1 || c > 2) return 0
            if (c == 2) { b = pr[2]; if (b !~ /^[0-9]+$/ || length(b) > 2 || (length(b) > 1 && substr(b,1,1) == "0") || b + 0 > 32) return 0 }
            if (split(pr[1], oct, ".") != 4) return 0
            for (i = 1; i <= 4; i++) { o = oct[i]; if (o !~ /^[0-9]+$/ || length(o) > 3 || (length(o) > 1 && substr(o,1,1) == "0") || o + 0 > 255) return 0 }
            return 1
        }
        { for (i = 1; i <= NF; i++) { if (!valid_cidr($i)) { print "guard_game: invalid src_ip entry: " $i > "/dev/stderr"; exit 1 }; print $i } }
    '
}

guard_game_udp_source_ports() { json_list "$_GUARD_POLICY_FILE" gaming.udpSourcePorts 2>/dev/null || true; }
guard_game_protected_udp_ports() { json_list "$_GUARD_POLICY_FILE" gaming.protectedUdpPorts 2>/dev/null || true; }

guard_game_udp_destination_ports() {
    if json_has "$_GUARD_POLICY_FILE" gaming.udpDestinationPorts; then json_list "$_GUARD_POLICY_FILE" gaming.udpDestinationPorts 2>/dev/null || true
    else json_list "$_GUARD_POLICY_FILE" gaming.udpPorts 2>/dev/null || true; fi
}

guard_game_safe_udp_destination_ports() {
    json_load "$_GUARD_POLICY_FILE" >/dev/null 2>&1 || return 0
    printf '%s\n' "$_JSON_FLAT_DATA" | LC_ALL=C awk -F '\t' '
        $1 ~ /^gaming\.protectedUdpPorts\.[0-9]+$/ { prot[$2] = 1; next }
        $1 ~ /^gaming\.udpDestinationPorts\.[0-9]+$/ { split($1, p, "."); i = p[3] + 0; dest[i] = $2; if (i > md) md = i; hd = 1; next }
        $1 ~ /^gaming\.udpPorts\.[0-9]+$/ { split($1, p, "."); i = p[3] + 0; leg[i] = $2; if (i > ml) ml = i; next }
        END {
            if (hd) { for (i = 0; i <= md; i++) if ((i in dest) && !(dest[i] in prot)) print dest[i] }
            else { for (i = 0; i <= ml; i++) if ((i in leg) && !(leg[i] in prot)) print leg[i] }
        }
    '
}

_guard_game_ip_in() { _w=$1; shift; for _x in "$@"; do [ "$_x" = "$_w" ] && return 0; done; return 1; }
guard_game_source_port_enabled() { _guard_game_ip_in "$1" $(guard_game_udp_source_ports); }
guard_game_destination_port_enabled() { _guard_game_ip_in "$1" $(guard_game_udp_destination_ports); }
guard_game_direct_available() { [ "$_GUARD_GAME_ENABLED" = 1 ] && [ "${_GUARD_OC_HEALTHY:-0}" = 1 ]; }

_guard_game_dest_ok() {
    _ggd_cidrs=$(json_list "$_GUARD_POLICY_FILE" gaming.destinationCidrs 2>/dev/null) || return 1
    [ -n "$_ggd_cidrs" ] || return 0
    case $1 in ''|*[!0-9.]*) return 1 ;; esac
    _GUARD_GD_DEST=$1 _GUARD_GD_CIDRS=$_ggd_cidrs LC_ALL=C awk '
        function ipv4(v,    p, c, i, n) {
            c = split(v, p, "."); if (c != 4) return -1; n = 0
            for (i = 1; i <= 4; i++) { if (p[i] !~ /^[0-9]+$/ || length(p[i]) > 3 || p[i] + 0 > 255) return -1; n = n * 256 + p[i] }
            return n
        }
        BEGIN {
            addr = ipv4(ENVIRON["_GUARD_GD_DEST"]); if (addr < 0) exit 1
            n = split(ENVIRON["_GUARD_GD_CIDRS"], e, /[[:space:]]+/); ok = 0
            for (i = 1; i <= n; i++) {
                if (e[i] == "") continue; f = split(e[i], c, "/"); bits = 32; if (f > 2) exit 1
                if (f == 2) { if (c[2] !~ /^[0-9]+$/ || length(c[2]) > 2 || c[2] + 0 > 32) exit 1; bits = c[2] + 0 }
                net = ipv4(c[1]); if (net < 0) exit 1; blk = 2 ^ (32 - bits)
                if (int(addr / blk) == int(net / blk)) ok = 1
            }
            exit !ok
        }
    '
}

guard_game_flow_eligible() {
    guard_game_direct_available || return 1
    case $1 in udp|UDP) ;; *) return 1 ;; esac
    if [ -n "$3" ] && guard_policy_port_in_list "$3" gaming.protectedUdpPorts; then return 1; fi
    _ggf_pm=0
    [ -n "$2" ] && guard_game_source_port_enabled "$2" && _ggf_pm=1
    [ -n "$3" ] && guard_game_destination_port_enabled "$3" && _ggf_pm=1
    [ "$_ggf_pm" = 1 ] || return 1
    _ggf_srcs=$(guard_game_src_ips) || return 1; [ -n "$_ggf_srcs" ] || return 1
    _guard_game_ip_in "$4" $_ggf_srcs || return 1
    ! json_has "$_GUARD_POLICY_FILE" gaming.destinationCidrs || _guard_game_dest_ok "$5"
}

_guard_game_render_scoped() {
    guard_game_direct_available && guard_dataplane_ready || return 0
    _guard_gr_oif=$(guard_dataplane_direct_iface 2>/dev/null) || return 0
    _guard_gr_cap=$(guard_dataplane_capability_mark 2>/dev/null) || return 0
    _ggr_srcs=$_GUARD_DATAPLANE_SRCS; _ggr_sp=$_GUARD_DATAPLANE_SOURCE_PORTS; _ggr_dp=$_GUARD_DATAPLANE_DESTINATION_PORTS
    [ -n "$_guard_gr_oif" ] && [ -n "$_guard_gr_cap" ] && [ -n "$_ggr_srcs" ] || return 0
    [ -n "$_ggr_sp" ] || [ -n "$_ggr_dp" ] || return 0

    _guard_kill_add_set gaming_src ipv4_addr gaming-src interval
    _guard_kill_add_elements gaming_src $_ggr_srcs
    _ggr_dm=
    if [ -n "$_GUARD_DATAPLANE_DESTINATION_CIDRS" ]; then
        _guard_kill_add_set gaming_dst ipv4_addr gaming-dst interval
        _guard_kill_add_elements gaming_dst $_GUARD_DATAPLANE_DESTINATION_CIDRS
        _ggr_dm='ip daddr @gaming_dst '
    fi
    if [ -n "$_ggr_sp" ]; then _guard_kill_add_set gaming_udp_source inet_service gaming-udp-source; _guard_kill_add_elements gaming_udp_source $_ggr_sp; fi
    if [ -n "$_ggr_dp" ]; then _guard_kill_add_set gaming_udp_destination inet_service gaming-udp-destination; _guard_kill_add_elements gaming_udp_destination $_ggr_dp; fi

    printf 'add chain %s %s gaming_egress { type filter hook forward priority -151; policy accept; }\n' "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE"
    if [ -n "$_ggr_sp" ]; then
        _guard_kill_add_rule gaming_egress "ip saddr @gaming_src ip daddr != @lan_rfc1918 ${_ggr_dm}udp dport != @protected_udp udp sport @gaming_udp_source meta mark != $_guard_gr_cap reject" game-udp-source-capability
        _guard_kill_add_rule gaming_egress "ip saddr @gaming_src ip daddr != @lan_rfc1918 ${_ggr_dm}meta mark $_guard_gr_cap oifname != \"$_guard_gr_oif\" udp dport != @protected_udp udp sport @gaming_udp_source reject" game-udp-source-egress
        _guard_kill_add_rule forward "ip saddr @gaming_src ${_ggr_dm}meta mark $_guard_gr_cap oifname \"$_guard_gr_oif\" udp sport @gaming_udp_source meta mark set 0 accept" game-udp-source
    fi
    if [ -n "$_ggr_dp" ]; then
        _guard_kill_add_rule gaming_egress "ip saddr @gaming_src ip daddr != @lan_rfc1918 ${_ggr_dm}udp dport @gaming_udp_destination meta mark != $_guard_gr_cap reject" game-udp-destination-capability
        _guard_kill_add_rule gaming_egress "ip saddr @gaming_src ip daddr != @lan_rfc1918 ${_ggr_dm}meta mark $_guard_gr_cap oifname != \"$_guard_gr_oif\" udp dport @gaming_udp_destination reject" game-udp-destination-egress
        _guard_kill_add_rule forward "ip saddr @gaming_src ${_ggr_dm}meta mark $_guard_gr_cap oifname \"$_guard_gr_oif\" udp dport @gaming_udp_destination meta mark set 0 accept" game-udp-destination
    fi
}

guard_game_render() {
    _ggs=$(guard_game_src_ips) || return 1
    _ggc=$(json_list "$_GUARD_POLICY_FILE" gaming.destinationCidrs 2>/dev/null) || return 1
    guard_dataplane_prepare "$_ggs" "$(guard_game_udp_source_ports)" "$(guard_game_safe_udp_destination_ports)" "$_ggc" "$(guard_game_protected_udp_ports)" || return $?
    _guard_game_render_scoped || return $?
    guard_dataplane_render
}
# END MODULE: guard-gaming

# BEGIN MODULE: guard-context
# Shared invocation context cache and temp/lock lifecycle for openclash-guard.
# Prefix: guard_ctx_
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
# END MODULE: guard-context

# BEGIN MODULE: guard-template
# Data-driven template matcher and apply. Detection never auto-applies.
# Prefix: guard_template_
_GUARD_TEMPLATE_APPLY_KEYS="guard.kill_switch guard.dns_kill_switch dns.ownership gaming.blanket_udp_bypass gaming.protect_udp_443 mode policy.refresh"

_guard_template_catalog_path() {
    [ -n "${GUARD_TEMPLATES_FILE:-}" ] && { printf '%s\n' "$GUARD_TEMPLATES_FILE"; return 0; }
    printf '%s/openclash-guard-templates.json\n' "$(dirname "$(_guard_policy_default_path)")"
}

guard_template_validate_file() {
    [ -f "${1:-}" ] && json_load "$1" || return 1
    printf '%s\n' "$_JSON_FLAT_DATA" | LC_ALL=C awk -F '\t' '
        $0 != "" && $1 != "" {
            v = $0; sub(/^[^\t]*\t/, "", v)
            if ($1 == "schemaVersion" && !gv++) ver = v
            if ($1 == "templates" || index($1, "templates.") == 1) ht = 1
        }
        END { exit (ver == "1" && ht) ? 0 : 1 }
    '
}

_guard_template_eval_awk() {
    _gte_t=${3:-}
    json_load "$1" || return 1; _gte_c=$_JSON_FLAT_DATA
    json_load "$2" || return 1; _gte_e=$_JSON_FLAT_DATA
    { printf '%s\n<<<GUARD_ENV_SPLIT>>>\n%s\n' "$_gte_c" "$_gte_e"; } | GUARD_TARGET_ID="$_gte_t" LC_ALL=C awk -F '\t' '
        function norm_path(p,    out, pre, idx, rest) {
            if (p ~ /^(\$\.|@\.|\.)/) p = substr(p, (p ~ /^\./ ? 2 : 3))
            while (match(p, /\[[0-9]+\]/)) {
                out = out substr(p, 1, RSTART - 1) "." substr(p, RSTART + 1, RLENGTH - 2)
                p = substr(p, RSTART + RLENGTH)
            }
            return out p
        }
        function add_cat(k, v,    d, p, i, pf, par, ch) {
            if (!(k in cv)) cv[k] = v
            d = split(k, p, "."); pf = p[1]; chas[pf] = 1
            for (i = 2; i <= d; i++) {
                par = pf; ch = p[i]
                if (!((par, ch) in ccs)) { ccs[par, ch] = 1; cc[par, ++ccn[par]] = ch }
                pf = par "." ch; chas[pf] = 1
            }
            if (v == "[]") clist[k] = 1
            if (d >= 2 && p[d] ~ /^[0-9]+$/) clist[substr(k, 1, length(k) - length(p[d]) - 1)] = 1
        }
        function add_env(k, v,    d, p, i, pf, par, idx) {
            if (!(k in ev)) ev[k] = v
            d = split(k, p, "."); pf = p[1]; ehas[pf] = 1
            for (i = 2; i <= d; i++) { pf = pf "." p[i]; ehas[pf] = 1 }
            if (v == "[]") elist[k] = 1
            if (d >= 2 && p[d] ~ /^[0-9]+$/) {
                par = substr(k, 1, length(k) - length(p[d]) - 1); idx = p[d] + 0; elist[par] = 1
                if (!((par, idx) in els)) { els[par, idx] = 1; el[par, idx] = v; if (!(par in elm) || idx > elm[par]) elm[par] = idx }
            }
        }
        function eval_leaf(px,    rp, pa, lhs, rhs, ip, n, i, ch, nd, m, k, w, h) {
            if (!((px ".path") in cv)) return 0
            rp = cv[px ".path"]; if (rp == "") return 0
            pa = norm_path(rp); lhs = (pa in ev) ? ev[pa] : ""
            if ((px ".eq") in chas) return ((px ".eq") in cv) && lhs == cv[px ".eq"]
            if ((px ".ne") in chas) return ((px ".ne") in cv) && lhs != cv[px ".ne"]
            if ((px ".in") in chas) {
                ip = px ".in"; if (!(ip in clist)) return 0
                n = ccn[ip] + 0
                for (i = 1; i <= n; i++) { ch = cc[ip, i]; if (((ip "." ch) in cv) && cv[ip "." ch] == lhs) return 1 }
                return 0
            }
            if ((px ".contains") in chas) {
                if (!((px ".contains") in cv)) return 0; nd = cv[px ".contains"]
                if (pa in elist) {
                    if (pa in elm) { m = elm[pa]; for (k = 0; k <= m; k++) if (((pa, k) in el) && el[pa, k] == nd) return 1 }
                    return 0
                }
                return (pa in ev) && (nd == "" || index(ev[pa], nd) > 0)
            }
            if ((px ".gte") in chas) { rhs = cv[px ".gte"]; return ((px ".gte") in cv) && lhs ~ /^[0-9]+$/ && rhs ~ /^[0-9]+$/ && (lhs + 0) >= (rhs + 0) }
            if ((px ".lte") in chas) { rhs = cv[px ".lte"]; return ((px ".lte") in cv) && lhs ~ /^[0-9]+$/ && rhs ~ /^[0-9]+$/ && (lhs + 0) <= (rhs + 0) }
            if ((px ".exists") in chas) {
                w = ((px ".exists") in cv) ? cv[px ".exists"] : "true"; h = (pa in ehas) ? 1 : 0
                return (w == "true" || w == "1") ? h : ((w == "false" || w == "0") ? !h : 0)
            }
            return 0
        }
        function eval_node(px,    ap, n, i, ch) {
            ap = px ".all"
            if (ap in chas) {
                n = ccn[ap] + 0; if (!n) return 0
                for (i = 1; i <= n; i++) { ch = cc[ap, i]; if (ch != "" && !eval_node(ap "." ch)) return 0 }
                return 1
            }
            ap = px ".any"
            if (ap in chas) {
                n = ccn[ap] + 0
                for (i = 1; i <= n; i++) { ch = cc[ap, i]; if (ch != "" && eval_node(ap "." ch)) return 1 }
                return 0
            }
            if ((px ".not") in chas) return !eval_node(px ".not")
            return eval_leaf(px)
        }
        $0 == "<<<GUARD_ENV_SPLIT>>>" { ie = 1; next }
        $0 == "" || $1 == "" { next }
        { v = $0; sub(/^[^\t]*\t/, "", v); if (ie) add_env($1, v); else add_cat($1, v) }
        END {
            tgt = ENVIRON["GUARD_TARGET_ID"]
            if (tgt != "") exit ((("templates." tgt) in chas) && eval_node("templates." tgt ".when")) ? 0 : 1
            nt = ccn["templates"] + 0
            for (i = 1; i <= nt; i++) {
                id = cc["templates", i]; if (id == "" || !eval_node("templates." id ".when")) continue
                matched[id] = 1; sk = "templates." id ".recommendation.severity"
                s = (sk in cv) ? cv[sk] : "info"
                rk[id] = (s == "high") ? 0 : ((s == "medium") ? 1 : ((s == "info") ? 2 : 9))
            }
            for (r = 0; r <= 3; r++) {
                rt = (r == 3 ? 9 : r)
                for (i = 1; i <= nt; i++) { id = cc["templates", i]; if (id != "" && matched[id] && rk[id] == rt) print id }
            }
        }
    '
}

guard_template_match() {
    [ -n "${1:-}" ] && [ -n "${2:-}" ] && [ -n "${3:-}" ] || { printf '%s\n' "guard_template_match: usage: catalog id env.json" >&2; return 2; }
    _guard_template_eval_awk "$1" "$3" "$2"
}
guard_template_matches() { _guard_template_eval_awk "${1:-}" "${2:-}" ""; }

_guard_template_require_catalog() {
    _GUARD_TEMPLATE_FILE=$(_guard_template_catalog_path)
    [ -f "$_GUARD_TEMPLATE_FILE" ] || { cli_error "template catalog missing: $_GUARD_TEMPLATE_FILE"; return 1; }
    guard_template_validate_file "$_GUARD_TEMPLATE_FILE" || { cli_error "invalid template catalog: $_GUARD_TEMPLATE_FILE"; return 1; }
}

_guard_template_env_file() {
    guard_ctx_ensure_env
    _gtef=$(file_mktemp) || return 1
    guard_env_json > "$_gtef"; printf '%s\n' "$_gtef"
}

guard_intent_ensure_sections() {
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && return 0
    command -v uci >/dev/null 2>&1 || { printf '%s\n' "uci: command not found" >&2; return 127; }
    _gp=${GUARD_UCI_CONFIG_FILE:-${GUARD_PREFIX:-}/etc/config/openclash_guard}
    if [ -e "$_gp" ]; then
        [ -f "$_gp" ] || { cli_error "UCI config path is not a regular file: $_gp"; return 1; }
    else
        _gd=$(dirname "$_gp"); mkdir -p "$_gd" || return 1
        _gt=$(file_mktemp "$_gd") || return 1
        printf '%s\n' '# OpenClash Guard UCI configuration.' > "$_gt" && chmod 0644 "$_gt" && file_atomic_replace "$_gp" "$_gt" || { rm -f "$_gt"; return 1; }
        rm -f "$_gt"
    fi
    uci_set openclash_guard.main openclash_guard
    uci_set openclash_guard.udp udp
}

_guard_template_bool_uci() { case $1 in true|1) printf '1\n' ;; false|0) printf '0\n' ;; *) return 1 ;; esac; }
_guard_template_set() {
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && { printf 'would set %s=%s\n' "$1" "$2"; return 0; }
    uci_set "$1" "$2"
}

_guard_template_apply_key() {
    case $1 in
        guard.kill_switch) _v=$(_guard_template_bool_uci "$2") || return 1; _guard_template_set openclash_guard.main.kill_switch "$_v" ;;
        guard.dns_kill_switch) _v=$(_guard_template_bool_uci "$2") || return 1; _guard_template_set openclash_guard.main.dns_kill_switch "$_v" ;;
        dns.ownership) [ "$2" = preserve ] || { cli_error "dns.ownership must be preserve"; return 1; }; _guard_template_set openclash_guard.main.dns_ownership preserve ;;
        gaming.blanket_udp_bypass) _v=$(_guard_template_bool_uci "$2") || return 1; [ "$_v" != 1 ] || { cli_error "refusing to enable blanket UDP bypass"; return 1; }; _guard_template_set openclash_guard.udp.blanket_udp_bypass 0 ;;
        gaming.protect_udp_443) _v=$(_guard_template_bool_uci "$2") || return 1; [ "$_v" = 1 ] || { cli_error "UDP/443 protection cannot be disabled"; return 1; }; _guard_template_set openclash_guard.udp.protect_udp_443 1 ;;
        mode) case $2 in auto|strict|manual) _guard_template_set openclash_guard.main.mode "$2" ;; *) cli_error "invalid mode: $2"; return 1 ;; esac ;;
        policy.refresh) _v=$(_guard_template_bool_uci "$2") || return 1; _guard_template_set openclash_guard.main.policy_refresh "$_v" ;;
        *) cli_error "unknown apply key: $1"; return 1 ;;
    esac
}

_guard_template_dump_apply() {
    for _gtk in $_GUARD_TEMPLATE_APPLY_KEYS; do
        json_has "$1" "templates.${2}.apply.${_gtk}" && _gtv=$(json_get "$1" "templates.${2}.apply.${_gtk}") && printf '%s=%s\n' "$_gtk" "$_gtv" || true
    done
}

_guard_template_print_one() {
    _gt_t=$(json_get "$1" "templates.${2}.title") || _gt_t=$2
    _gt_s=$(json_get "$1" "templates.${2}.recommendation.severity") || _gt_s=info
    _gt_r=$(json_get "$1" "templates.${2}.recommendation.reason") || _gt_r=
    printf '[%s] %s\n  %s\n' "$(printf '%s' "$_gt_s" | tr a-z A-Z)" "$2" "$_gt_r"
    if [ "${3:-0}" = 1 ]; then
        printf '  title: %s\n  detected: %s\n  risk: %s\n  proposed:\n' \
            "$_gt_t" "$(json_get "$1" "templates.${2}.description" 2>/dev/null || true)" \
            "$(json_get "$1" "templates.${2}.recommendation.risk" 2>/dev/null || true)"
        _guard_template_dump_apply "$1" "$2" | sed 's/^/    /'
    fi
    printf '\n  Apply:\n    openclash-guard template apply %s\n' "$2"
}

guard_cmd_template_list() {
    _guard_template_require_catalog || return $?
    _gtl_j=0; _gtl_e=0
    while [ "$#" -gt 0 ]; do
        case $1 in --json) _gtl_j=1; shift ;; --explain) _gtl_e=1; shift ;; *) cli_die "unknown template list option: $1" 2 ;; esac
    done
    _gtl_ids=$(json_keys "$_GUARD_TEMPLATE_FILE" templates) || _gtl_ids=
    if [ "$_gtl_j" = 1 ] || [ "$_GUARD_JSON" = 1 ]; then
        printf '{"templates":['; _f=1
        for _id in $_gtl_ids; do [ -n "$_id" ] || continue; [ "$_f" = 1 ] && _f=0 || printf ','; printf '"%s"' "$(_guard_env_json_string "$_id")"; done
        printf ']}\n'; return 0
    fi
    cli_section "Templates"
    for _id in $_gtl_ids; do
        [ -n "$_id" ] || continue
        cli_kv "$_id" "$(json_get "$_GUARD_TEMPLATE_FILE" "templates.${_id}.title" 2>/dev/null || true)"
        [ "$_gtl_e" = 1 ] && _guard_template_dump_apply "$_GUARD_TEMPLATE_FILE" "$_id" | sed 's/^/  /'
    done
}

guard_cmd_template_suggest() {
    _gts_j=${_GUARD_JSON:-0}; _gts_e=0; _gts_s=
    while [ "$#" -gt 0 ]; do
        case $1 in
            --json) _gts_j=1; shift ;; --explain) _gts_e=1; shift ;;
            --service) _gts_s=$2; shift 2 ;; *) cli_die "unknown template suggest option: $1" 2 ;;
        esac
    done
    _guard_template_require_catalog || return $?
    export GUARD_SERVICE_ID=$_gts_s
    _gts_env=$(_guard_template_env_file) || return $?
    _gts_ids=$(guard_template_matches "$_GUARD_TEMPLATE_FILE" "$_gts_env") || _gts_ids=
    rm -f "$_gts_env"
    if [ "$_gts_j" = 1 ]; then
        printf '{"suggestions":['; _f=1
        for _id in $_gts_ids; do
            [ -n "$_id" ] || continue; [ "$_f" = 1 ] && _f=0 || printf ','
            _sv=$(json_get "$_GUARD_TEMPLATE_FILE" "templates.${_id}.recommendation.severity" 2>/dev/null) || _sv=info
            _cf=$(json_get "$_GUARD_TEMPLATE_FILE" "templates.${_id}.recommendation.confidence" 2>/dev/null) || _cf=high
            _rs=$(json_get "$_GUARD_TEMPLATE_FILE" "templates.${_id}.recommendation.reason" 2>/dev/null) || _rs=
            printf '{"id":"%s","severity":"%s","confidence":"%s","reason":"%s","applyCommand":"openclash-guard template apply %s"}' \
                "$(_guard_env_json_string "$_id")" "$(_guard_env_json_string "$_sv")" \
                "$(_guard_env_json_string "$_cf")" "$(_guard_env_json_string "$_rs")" "$(_guard_env_json_string "$_id")"
        done
        printf ']}\n'; return 0
    fi
    cli_section "Suggested Templates"; _any=0
    for _id in $_gts_ids; do [ -n "$_id" ] || continue; _any=1; printf '\n'; _guard_template_print_one "$_GUARD_TEMPLATE_FILE" "$_id" "$_gts_e"; done
    [ "$_any" = 1 ] || cli_info "no templates matched"
}

guard_cmd_template_show() {
    _gth_j=${_GUARD_JSON:-0}; _gth_id=
    while [ "$#" -gt 0 ]; do
        case $1 in
            --json) _gth_j=1; shift ;; --explain) shift ;; --*) cli_die "unknown template show option: $1" 2 ;;
            *) [ -z "$_gth_id" ] || cli_die "duplicate template id" 2; _gth_id=$1; shift ;;
        esac
    done
    [ -n "$_gth_id" ] || { cli_error "usage: openclash-guard template show <id>"; return 2; }
    _guard_template_require_catalog || return $?
    json_has "$_GUARD_TEMPLATE_FILE" "templates.${_gth_id}" || { cli_error "unknown template: $_gth_id"; return 1; }
    if [ "$_gth_j" = 1 ]; then
        printf '{"id":"%s","title":"%s","description":"%s","severity":"%s","confidence":"%s","reason":"%s","risk":"%s","apply":{' \
            "$(_guard_env_json_string "$_gth_id")" \
            "$(_guard_env_json_string "$(json_get "$_GUARD_TEMPLATE_FILE" "templates.${_gth_id}.title")")" \
            "$(_guard_env_json_string "$(json_get "$_GUARD_TEMPLATE_FILE" "templates.${_gth_id}.description")")" \
            "$(_guard_env_json_string "$(json_get "$_GUARD_TEMPLATE_FILE" "templates.${_gth_id}.recommendation.severity")")" \
            "$(_guard_env_json_string "$(json_get "$_GUARD_TEMPLATE_FILE" "templates.${_gth_id}.recommendation.confidence")")" \
            "$(_guard_env_json_string "$(json_get "$_GUARD_TEMPLATE_FILE" "templates.${_gth_id}.recommendation.reason")")" \
            "$(_guard_env_json_string "$(json_get "$_GUARD_TEMPLATE_FILE" "templates.${_gth_id}.recommendation.risk")")"
        _f=1
        for _k in $_GUARD_TEMPLATE_APPLY_KEYS; do
            json_has "$_GUARD_TEMPLATE_FILE" "templates.${_gth_id}.apply.${_k}" || continue
            _v=$(json_get "$_GUARD_TEMPLATE_FILE" "templates.${_gth_id}.apply.${_k}") || continue
            [ "$_f" = 1 ] && _f=0 || printf ','
            case $_v in true|false) printf '"%s":%s' "$(_guard_env_json_string "$_k")" "$_v" ;;
                *) printf '"%s":"%s"' "$(_guard_env_json_string "$_k")" "$(_guard_env_json_string "$_v")" ;; esac
        done
        printf '}}\n'; return 0
    fi
    cli_section "$_gth_id"; _guard_template_print_one "$_GUARD_TEMPLATE_FILE" "$_gth_id" 1
}

guard_cmd_template_apply() {
    _gta_id=
    while [ "$#" -gt 0 ]; do
        case $1 in
            --json) _GUARD_JSON=1; shift ;; --yes|-y) cli_set_assume_yes 1; shift ;; --dry-run) GUARD_DRY_RUN=1; shift ;;
            --*) cli_die "unknown template apply option: $1" 2 ;;
            *) [ -z "$_gta_id" ] || cli_die "duplicate template id" 2; _gta_id=$1; shift ;;
        esac
    done
    [ -n "$_gta_id" ] || { cli_error "usage: openclash-guard template apply <id> [--dry-run] [--yes]"; return 2; }
    _guard_template_require_catalog || return $?
    json_has "$_GUARD_TEMPLATE_FILE" "templates.${_gta_id}" || { cli_error "unknown template: $_gta_id"; return 1; }
    _gta_env=$(_guard_template_env_file) || return $?; rm -f "$_gta_env"
    if [ "${GUARD_DRY_RUN:-0}" != 1 ] && ! cli_confirm "Apply template ${_gta_id}?"; then
        cli_error "refusing to apply without confirmation (pass --yes)"; return 1
    fi
    cli_section "template ${_gta_id}"
    _guard_template_dump_apply "$_GUARD_TEMPLATE_FILE" "$_gta_id"
    guard_intent_ensure_sections || return $?
    for _k in $_GUARD_TEMPLATE_APPLY_KEYS; do
        json_has "$_GUARD_TEMPLATE_FILE" "templates.${_gta_id}.apply.${_k}" || continue
        _v=$(json_get "$_GUARD_TEMPLATE_FILE" "templates.${_gta_id}.apply.${_k}") || continue
        _guard_template_apply_key "$_k" "$_v" || return $?
    done
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && { cli_info "dry-run: no UCI written"; return 0; }
    uci_commit_if_changed openclash_guard || return $?
    guard_cmd_reconcile
}

guard_cmd_template() {
    _gtc_sub=${1:-}; [ "$#" -gt 0 ] && shift
    case $_gtc_sub in
        list) guard_cmd_template_list "$@" ;; suggest) guard_cmd_template_suggest "$@" ;;
        show) guard_cmd_template_show "$@" ;; apply) guard_cmd_template_apply "$@" ;;
        *) printf '%s\n' "usage: openclash-guard template list|suggest|show|apply" >&2; return 2 ;;
    esac
}
# END MODULE: guard-template

# BEGIN MODULE: guard-install-state
# Read-only OpenClash Guard installation paths, service status, and setup validator.
# Prefix: guard_install_
_guard_install_root() { printf '%s\n' "${GUARD_PREFIX:-}"; }
_guard_install_bin() { printf '%s/usr/bin/openclash-guard\n' "$(_guard_install_root)"; }
_guard_install_etc() { printf '%s/etc/openclash-guard\n' "$(_guard_install_root)"; }
_guard_install_init() { printf '%s/etc/init.d/openclash-guard\n' "$(_guard_install_root)"; }
_guard_install_hotplug() { printf '%s/etc/hotplug.d/firewall/99-openclash-guard\n' "$(_guard_install_root)"; }
_guard_install_fw4() { printf '%s/etc/openclash-guard/fw4.include\n' "$(_guard_install_root)"; }
_guard_install_oc_hook() { printf '%s/usr/lib/openclash-guard/on-openclash-restart\n' "$(_guard_install_root)"; }
_guard_install_oc_custom_hook() { printf '%s/etc/openclash/custom/openclash_custom_firewall_rules.sh\n' "$(_guard_install_root)"; }
_guard_install_observations() { printf '%s/environment.json\n' "$(_guard_install_etc)"; }

_GUARD_INSTALL_OC_BEGIN='# BEGIN OPENCLASH-GUARD MANAGED'
_GUARD_INSTALL_OC_END='# END OPENCLASH-GUARD MANAGED'
_GUARD_SETUP_INVALID_REASON=

_guard_install_uci_get() {
    if command -v uci_get_var >/dev/null 2>&1; then uci_get_var "$1" "$2" "$3" 2>/dev/null || eval "$1=\$3"
    else _gi_u=$(uci_get_default "$2" "$3" 2>/dev/null || printf '%s' "$3"); eval "$1=\$_gi_u"; fi
}

_guard_install_fw4_registration_valid() {
    command -v uci >/dev/null 2>&1 || return 1
    command -v uci_preload >/dev/null 2>&1 && uci_preload firewall || true
    _guard_install_uci_get _gfw_t firewall.openclash_guard ''
    _guard_install_uci_get _gfw_ty firewall.openclash_guard.type ''
    _guard_install_uci_get _gfw_p firewall.openclash_guard.path ''
    _guard_install_uci_get _gfw_e firewall.openclash_guard.enabled 0
    [ "$_gfw_t" = include ] && [ "$_gfw_ty" = script ] && [ "$_gfw_p" = "$(_guard_install_fw4)" ] && [ "$_gfw_e" = 1 ]
}

_guard_install_openclash_hook_valid() {
    [ -d "$(_guard_install_root)/etc/openclash" ] || return 0
    _gi_f=$(_guard_install_oc_custom_hook); _gi_c="[ -x \"$(_guard_install_oc_hook)\" ] && \"$(_guard_install_oc_hook)\""
    [ -x "$_gi_f" ] || return 1
    [ "$(grep -Fxc "$_GUARD_INSTALL_OC_BEGIN" "$_gi_f" 2>/dev/null || true)" -eq 1 ] && \
        [ "$(grep -Fxc "$_GUARD_INSTALL_OC_END" "$_gi_f" 2>/dev/null || true)" -eq 1 ] && \
        grep -Fqx "$_gi_c" "$_gi_f" >/dev/null 2>&1
}

_guard_install_service_control() {
    [ -n "${GUARD_SERVICE_CONTROL:-}" ] && { printf '%s\n' "$GUARD_SERVICE_CONTROL"; return 0; }
    [ -n "${GUARD_PREFIX:-}" ] && return 1
    _guard_install_init
}

_guard_install_service_state() {
    _giss_c=$(_guard_install_service_control) || { printf 'deferred\n'; return 0; }
    [ -x "$_giss_c" ] || { printf 'missing\n'; return 1; }
    "$_giss_c" enabled >/dev/null 2>&1 && { printf 'enabled\n'; return 0; }
    printf 'disabled\n'; return 1
}

guard_install_validate() {
    _GUARD_SETUP_INVALID_REASON=
    _giv_bin=$(_guard_install_bin); _giv_pol=$(_guard_policy_default_path)
    _giv_tpl=$(dirname "$_giv_pol")/openclash-guard-templates.json; _giv_obs=$(_guard_install_observations)
    _giv_st=$(_guard_distribution_state_path)
    if [ ! -x "$_giv_bin" ] || ! guard_distribution_validate_bundle "$_giv_bin" >/dev/null 2>&1; then
        _GUARD_SETUP_INVALID_REASON="verified Guard runtime bundle is missing"; return 1; fi
    if ! guard_policy_validate_file "$_giv_pol" >/dev/null 2>&1; then
        _GUARD_SETUP_INVALID_REASON="runtime policy is missing or invalid"; return 1; fi
    if ! guard_template_validate_file "$_giv_tpl" >/dev/null 2>&1; then
        _GUARD_SETUP_INVALID_REASON="template catalog is missing or invalid"; return 1; fi
    if ! json_load "$_giv_obs" >/dev/null 2>&1 || [ "$(json_get "$_giv_obs" schemaVersion 2>/dev/null || printf 0)" != 1 ]; then
        _GUARD_SETUP_INVALID_REASON="validated environment observations are missing"; return 1; fi
    if [ ! -f "$_giv_st" ] || [ -z "$(_guard_distribution_selected 2>/dev/null || true)" ]; then
        _GUARD_SETUP_INVALID_REASON="distribution source metadata is missing"; return 1; fi
    for _giv_h in "$(_guard_install_init)" "$(_guard_install_hotplug)" "$(_guard_install_fw4)" "$(_guard_install_oc_hook)"; do
        [ -x "$_giv_h" ] || { _GUARD_SETUP_INVALID_REASON="required runtime hook is missing: $_giv_h"; return 1; }
    done
    _guard_install_fw4_registration_valid || { _GUARD_SETUP_INVALID_REASON="fw4 include is not registered in firewall UCI"; return 1; }
    _guard_install_openclash_hook_valid || { _GUARD_SETUP_INVALID_REASON="OpenClash post-firewall lifecycle hook is not wired"; return 1; }
    if ! command -v uci >/dev/null 2>&1; then _GUARD_SETUP_INVALID_REASON="required Guard UCI configuration is incomplete"; return 1; fi
    command -v uci_preload >/dev/null 2>&1 && uci_preload openclash_guard || true
    _guard_install_uci_get _giv_en openclash_guard.main.enabled 0
    _guard_install_uci_get _giv_do openclash_guard.main.dns_ownership ''
    _guard_install_uci_get _giv_p4 openclash_guard.udp.protect_udp_443 0
    if [ "$_giv_en" != 1 ] || [ "$_giv_do" != preserve ] || [ "$_giv_p4" != 1 ]; then
        _GUARD_SETUP_INVALID_REASON="required Guard UCI configuration is incomplete"; return 1
    fi
}
# END MODULE: guard-install-state

# BEGIN MODULE: guard-preflight
# Complete read-only bootstrap discovery for OpenClash Guard.
# Prefix: guard_preflight_
_GUARD_PREFLIGHT_COMPLETE=0; _GUARD_PREFLIGHT_POLICY_FILE=; _GUARD_PREFLIGHT_TEMPLATES_FILE=
_GUARD_PREFLIGHT_SOURCE=; _GUARD_PREFLIGHT_POLICY_URL=; _GUARD_PREFLIGHT_TEMPLATES_URL=
_GUARD_PREFLIGHT_SOURCE_REASON=; _GUARD_PREFLIGHT_DIRECT_REASON=; _GUARD_PREFLIGHT_PROXY_REASON=
_GUARD_PREFLIGHT_TEMPLATE_IDS=; _GUARD_PREFLIGHT_TEMPLATE_REASON=; _GUARD_PREFLIGHT_SETUP_VALID=0
_GUARD_PREFLIGHT_SETUP_REASON=; _GUARD_PREFLIGHT_GUARD_INSTALLED=0; _GUARD_PREFLIGHT_CACHE_DIR=
_GUARD_PREFLIGHT_CACHE_TEMP=0; _GUARD_PREFLIGHT_POLICY_TEMP=0; _GUARD_PREFLIGHT_TEMPLATES_TEMP=0

guard_runtime_source() { printf '%s\n' "${_GUARD_PREFLIGHT_SOURCE:-none}"; }

guard_preflight_cleanup() {
    [ "${_GUARD_PREFLIGHT_POLICY_TEMP:-0}" = 1 ] && [ -f "${_GUARD_PREFLIGHT_POLICY_FILE:-}" ] && rm -f "$_GUARD_PREFLIGHT_POLICY_FILE"
    [ "${_GUARD_PREFLIGHT_TEMPLATES_TEMP:-0}" = 1 ] && [ -f "${_GUARD_PREFLIGHT_TEMPLATES_FILE:-}" ] && rm -f "$_GUARD_PREFLIGHT_TEMPLATES_FILE"
    if [ "${_GUARD_PREFLIGHT_CACHE_TEMP:-0}" = 1 ] && [ -d "${_GUARD_PREFLIGHT_CACHE_DIR:-}" ]; then
        rm -f "$_GUARD_PREFLIGHT_CACHE_DIR/direct.json" "$_GUARD_PREFLIGHT_CACHE_DIR"/route-*.json 2>/dev/null || true
        rmdir "$_GUARD_PREFLIGHT_CACHE_DIR" 2>/dev/null || true
    fi
    _GUARD_PREFLIGHT_POLICY_FILE=; _GUARD_PREFLIGHT_TEMPLATES_FILE=; _GUARD_PREFLIGHT_CACHE_DIR=
    _GUARD_PREFLIGHT_CACHE_TEMP=0; _GUARD_PREFLIGHT_POLICY_TEMP=0; _GUARD_PREFLIGHT_TEMPLATES_TEMP=0
}

guard_preflight_stage_distribution() {
    case ${1:-auto} in
        auto) _gps_list="github-raw jsdelivr" ;;
        github-raw|raw|jsdelivr|cdn) _gps_list=$1 ;;
        *) _GUARD_PREFLIGHT_SOURCE_REASON="unsupported distribution source: ${1:-}"; return 2 ;;
    esac
    _gps_base=${2:-}
    [ "${_GUARD_PREFLIGHT_POLICY_TEMP:-0}" = 1 ] && [ -f "${_GUARD_PREFLIGHT_POLICY_FILE:-}" ] && rm -f "$_GUARD_PREFLIGHT_POLICY_FILE"
    [ "${_GUARD_PREFLIGHT_TEMPLATES_TEMP:-0}" = 1 ] && [ -f "${_GUARD_PREFLIGHT_TEMPLATES_FILE:-}" ] && rm -f "$_GUARD_PREFLIGHT_TEMPLATES_FILE"
    _GUARD_PREFLIGHT_POLICY_FILE=; _GUARD_PREFLIGHT_TEMPLATES_FILE=; _GUARD_PREFLIGHT_SOURCE=
    _GUARD_PREFLIGHT_POLICY_URL=; _GUARD_PREFLIGHT_TEMPLATES_URL=; _GUARD_PREFLIGHT_SOURCE_REASON=
    _GUARD_PREFLIGHT_POLICY_TEMP=0; _GUARD_PREFLIGHT_TEMPLATES_TEMP=0
    for _gps_item in $_gps_list; do
        _gps_pol=$(file_mktemp) || return 1
        _gps_tpl=$(file_mktemp) || { rm -f "$_gps_pol"; return 1; }
        _gps_pu=$(_guard_distribution_policy_url "$_gps_item" "$_gps_base") && \
            _gps_tu=$(_guard_distribution_templates_url "$_gps_item" "$_gps_base") || {
                rm -f "$_gps_pol" "$_gps_tpl"; continue
            }
        if fetch_http "$_gps_pu" "$_gps_pol" && guard_policy_validate_file "$_gps_pol" && \
            fetch_http "$_gps_tu" "$_gps_tpl" && guard_template_validate_file "$_gps_tpl"; then
            _GUARD_PREFLIGHT_POLICY_FILE=$_gps_pol; _GUARD_PREFLIGHT_TEMPLATES_FILE=$_gps_tpl
            _GUARD_PREFLIGHT_SOURCE=$_gps_item; _GUARD_PREFLIGHT_POLICY_URL=$_gps_pu; _GUARD_PREFLIGHT_TEMPLATES_URL=$_gps_tu
            _GUARD_PREFLIGHT_POLICY_TEMP=1; _GUARD_PREFLIGHT_TEMPLATES_TEMP=1
            return 0
        fi
        rm -f "$_gps_pol" "$_gps_tpl"
    done
    _GUARD_PREFLIGHT_SOURCE_REASON="no distribution source supplied a valid policy and template catalog"
    return 1
}

_guard_preflight_last_error() {
    _gple_l=$(tail -n 1 "$1" 2>/dev/null) || _gple_l=
    rm -f "$1"
    printf '%s\n' "${_gple_l:-$2}"
}

_guard_preflight_detect_direct() {
    [ -n "${GUARD_DIRECT_REGION:-}" ] && { _GUARD_NET_DIRECT_REGION=$GUARD_DIRECT_REGION; _GUARD_PREFLIGHT_DIRECT_REASON="provided by GUARD_DIRECT_REGION"; return 0; }
    _GUARD_NET_DIRECT_REGION=
    _gpd_e=$(file_mktemp) || return 1
    if guard_geo_detect_direct >/dev/null 2>"$_gpd_e"; then
        _GUARD_NET_DIRECT_REGION=$(guard_geo_cached_country direct 2>/dev/null) || _GUARD_NET_DIRECT_REGION=
        rm -f "$_gpd_e"
        [ -n "$_GUARD_NET_DIRECT_REGION" ] && { _GUARD_PREFLIGHT_DIRECT_REASON="direct HTTPS geo probe bypassed proxy environment"; return 0; }
    fi
    _GUARD_PREFLIGHT_DIRECT_REASON=$(_guard_preflight_last_error "$_gpd_e" "direct geo providers returned no usable country")
    return 1
}

_guard_preflight_detect_proxy() {
    _GUARD_PROXY_HEALTHY=0; _GUARD_PROXY_REGION=
    [ "$_GUARD_OC_INSTALLED" = 1 ] || { _GUARD_PREFLIGHT_PROXY_REASON="OpenClash is not installed"; return 1; }
    [ "$_GUARD_OC_RUNNING" = 1 ] || { _GUARD_PREFLIGHT_PROXY_REASON="OpenClash is not running"; return 1; }
    [ "$_GUARD_OC_HEALTHY" = 1 ] || { _GUARD_PREFLIGHT_PROXY_REASON="OpenClash runtime health probe failed"; return 1; }
    if [ -n "${GUARD_PROXY_REGION:-}" ]; then
        _GUARD_PROXY_REGION=$GUARD_PROXY_REGION; _GUARD_PROXY_HEALTHY=$(_guard_env_proxy_healthy)
        if guard_geo_discover_proxy_route; then
            _GUARD_PROXY_HEALTHY=1; _GUARD_PREFLIGHT_PROXY_REASON="provided by GUARD_PROXY_REGION; route capability discovered"
        else
            _GUARD_PREFLIGHT_PROXY_REASON="provided by GUARD_PROXY_REGION; route was not testable: ${_GUARD_GEO_ROUTE_REASON:-unavailable}"
        fi
        return 0
    fi
    guard_geo_discover_proxy_route || { _GUARD_PREFLIGHT_PROXY_REASON=${_GUARD_GEO_ROUTE_REASON:-OpenClash proxy route is unavailable}; return 1; }
    _gpp_e=$(file_mktemp) || return 1
    if guard_geo_detect_route "$_GUARD_GEO_ROUTE" >/dev/null 2>"$_gpp_e"; then
        _GUARD_PROXY_REGION=$(guard_geo_cached_country route "$_GUARD_GEO_ROUTE" 2>/dev/null) || _GUARD_PROXY_REGION=
        rm -f "$_gpp_e"
        [ -n "$_GUARD_PROXY_REGION" ] && { _GUARD_PROXY_HEALTHY=1; _GUARD_PREFLIGHT_PROXY_REASON="geo probe traversed $_GUARD_GEO_ROUTE"; return 0; }
    fi
    _GUARD_PREFLIGHT_PROXY_REASON=$(_guard_preflight_last_error "$_gpp_e" "no active OpenClash proxy route could be tested successfully")
    return 1
}

_guard_preflight_resolve_installed_pol() {
    _gp_p=$(_guard_policy_default_path)
    guard_policy_validate_file "$_gp_p" >/dev/null 2>&1 && { _GP_VAL=$_gp_p; return 0; }
    _GP_VAL=; return 1
}

_guard_preflight_resolve_installed_tpl() {
    _gp_t=$(_guard_template_catalog_path)
    guard_template_validate_file "$_gp_t" >/dev/null 2>&1 && { _GP_VAL=$_gp_t; return 0; }
    _GP_VAL=; return 1
}

guard_preflight_run() {
    guard_preflight_cleanup
    _GUARD_PREFLIGHT_COMPLETE=0; _GUARD_PREFLIGHT_SETUP_VALID=0; _GUARD_PREFLIGHT_SETUP_REASON=; _GUARD_PREFLIGHT_GUARD_INSTALLED=0
    guard_ctx_invalidate; guard_ctx_ensure_env
    [ -x "$(_guard_install_bin)" ] && _GUARD_PREFLIGHT_GUARD_INSTALLED=1
    _gpf_lp=; _gpf_lt=
    [ -n "${GUARD_POLICY_FILE:-}" ] && guard_policy_validate_file "$GUARD_POLICY_FILE" >/dev/null 2>&1 && _gpf_lp=$GUARD_POLICY_FILE
    for _gpf_c in "${GUARD_TEMPLATES_FILE:-}" "${GUARD_TEMPLATES_SOURCE:-}" "${GUARD_POLICY_FILE:+$(dirname "$GUARD_POLICY_FILE")/openclash-guard-templates.json}"; do
        [ -n "$_gpf_c" ] && guard_template_validate_file "$_gpf_c" >/dev/null 2>&1 && { _gpf_lt=$_gpf_c; break; }
    done
    if [ -n "$_gpf_lp" ] && [ -n "$_gpf_lt" ]; then
        _GUARD_PREFLIGHT_POLICY_FILE=$_gpf_lp; _GUARD_PREFLIGHT_TEMPLATES_FILE=$_gpf_lt
        _GUARD_PREFLIGHT_SOURCE=local; _GUARD_PREFLIGHT_POLICY_URL=; _GUARD_PREFLIGHT_TEMPLATES_URL=
        _GUARD_PREFLIGHT_POLICY_TEMP=0; _GUARD_PREFLIGHT_TEMPLATES_TEMP=0
    else
        guard_preflight_stage_distribution "${GUARD_DISTRIBUTION_SOURCE:-auto}" "${GUARD_POLICY_BASE_URL:-}" || true
    fi
    if [ -z "$_GUARD_PREFLIGHT_POLICY_FILE" ]; then
        if [ -n "$_gpf_lp" ]; then _GUARD_PREFLIGHT_POLICY_FILE=$_gpf_lp
        elif _guard_preflight_resolve_installed_pol; then _GUARD_PREFLIGHT_POLICY_FILE=$_GP_VAL; fi
    fi
    if [ -z "$_GUARD_PREFLIGHT_TEMPLATES_FILE" ]; then
        _guard_preflight_resolve_installed_tpl && _GUARD_PREFLIGHT_TEMPLATES_FILE=$_GP_VAL || true
    fi
    if [ -n "${GUARD_GEO_CACHE_DIR:-}" ] && [ -d "$GUARD_GEO_CACHE_DIR" ]; then
        _GUARD_PREFLIGHT_CACHE_DIR=$GUARD_GEO_CACHE_DIR; _GUARD_PREFLIGHT_CACHE_TEMP=0
    elif _gpf_gd=$(file_mktemp_dir); then
        _GUARD_PREFLIGHT_CACHE_DIR=$_gpf_gd; _GUARD_PREFLIGHT_CACHE_TEMP=1
        GUARD_GEO_CACHE_DIR=$_gpf_gd; export GUARD_GEO_CACHE_DIR
    else
        _GUARD_PREFLIGHT_DIRECT_REASON="unable to create temporary geo cache"
        _GUARD_PREFLIGHT_PROXY_REASON="unable to create temporary geo cache"
    fi
    if [ -n "$_GUARD_PREFLIGHT_POLICY_FILE" ] && [ -n "$_GUARD_PREFLIGHT_CACHE_DIR" ]; then
        _guard_preflight_detect_direct || true; _guard_preflight_detect_proxy || true
    else
        _GUARD_NET_DIRECT_REGION=; _GUARD_PROXY_REGION=
        : "${_GUARD_PREFLIGHT_DIRECT_REASON:=no validated runtime policy is available for geo providers}"
        : "${_GUARD_PREFLIGHT_PROXY_REASON:=no validated runtime policy is available for geo providers}"
    fi
    _GUARD_PREFLIGHT_TEMPLATE_IDS=; _gpf_cat=${_GUARD_PREFLIGHT_TEMPLATES_FILE:-}
    [ -n "$_gpf_cat" ] && [ -f "$_gpf_cat" ] || { _guard_preflight_resolve_installed_tpl && _gpf_cat=$_GP_VAL || _gpf_cat=; }
    if [ -z "$_gpf_cat" ]; then
        _GUARD_PREFLIGHT_TEMPLATE_REASON="no validated template catalog is available"
    elif _gpf_env=$(file_mktemp); then
        guard_env_json > "$_gpf_env"
        _GUARD_PREFLIGHT_TEMPLATE_IDS=$(guard_template_matches "$_gpf_cat" "$_gpf_env") || _GUARD_PREFLIGHT_TEMPLATE_IDS=
        rm -f "$_gpf_env"
        [ -n "$_GUARD_PREFLIGHT_TEMPLATE_IDS" ] && _GUARD_PREFLIGHT_TEMPLATE_REASON="matched against complete preflight environment" || \
            _GUARD_PREFLIGHT_TEMPLATE_REASON="validated catalog has no matching template"
    fi
    if guard_install_validate >/dev/null 2>&1; then
        _GUARD_PREFLIGHT_SETUP_VALID=1; _GUARD_PREFLIGHT_SETUP_REASON="complete runtime validated"
    elif [ -f "${_GUARD_PREFLIGHT_POLICY_FILE:-}" ] && command -v uci >/dev/null 2>&1 && \
         [ "$(uci_get_default openclash_guard.main.enabled 0 2>/dev/null || printf 0)" = 1 ]; then
        _GUARD_PREFLIGHT_SETUP_VALID=1; _GUARD_PREFLIGHT_SETUP_REASON="operational: policy loaded and Guard enabled in UCI"
    else
        _GUARD_PREFLIGHT_SETUP_REASON=${_GUARD_SETUP_INVALID_REASON:-runtime is not fully provisioned}
    fi
    _GUARD_PREFLIGHT_COMPLETE=1
}

guard_preflight_require_stage() {
    [ "${_GUARD_PREFLIGHT_COMPLETE:-0}" = 1 ] || guard_preflight_run
    [ -f "${_GUARD_PREFLIGHT_POLICY_FILE:-}" ] && [ -f "${_GUARD_PREFLIGHT_TEMPLATES_FILE:-}" ] && return 0
    cli_error "Setup requires a validated policy/template pair: ${_GUARD_PREFLIGHT_SOURCE_REASON:-unavailable}"
    return 1
}
# END MODULE: guard-preflight

# BEGIN MODULE: guard-install
# Interactive and headless installer. Headless never prompts.
# Prefix: guard_install_
_GUARD_INSTALL_VERSION_WARNING='WARNING: NO AUTO-UPGRADE AND NO AUTO-INSTALL. This checker is read-only; it never runs the installer or changes the runtime.'

_guard_install_published_sha() {
    case ${1:-auto} in
        auto) _gis_srcs='github-raw jsdelivr' ;;
        github-raw|raw|jsdelivr|cdn) _gis_srcs=$1 ;;
        *) return 2 ;;
    esac
    for _gis_i in $_gis_srcs; do
        _gis_m=$(file_mktemp) || return 1
        _gis_u=$(_guard_distribution_url "$_gis_i" "$_GUARD_DISTRIBUTION_MANIFEST") || { rm -f "$_gis_m"; continue; }
        _gis_s=
        if fetch_http "$_gis_u" "$_gis_m" && json_load "$_gis_m" >/dev/null 2>&1; then
            _gis_s=$(json_get "$_gis_m" sha256 2>/dev/null | tr 'A-F' 'a-f') || _gis_s=
        fi
        rm -f "$_gis_m"
        case $_gis_s in *[0-9a-f]*) ;; *) continue ;; esac
        [ "${#_gis_s}" -eq 64 ] || continue
        case $_gis_s in *[!0-9a-f]*) continue ;; esac
        printf '%s\n' "$_gis_s"; return 0
    done
    return 1
}

_guard_install_check_version() {
    _giv_bin=$(_guard_install_bin); _giv_is=; _giv_ps=; _giv_st=unavailable
    [ -f "$_giv_bin" ] && _giv_is=$(file_sha256 "$_giv_bin" 2>/dev/null) || _giv_is=
    _giv_ps=$(_guard_install_published_sha auto 2>/dev/null) || _giv_ps=
    if [ -n "$_giv_ps" ]; then
        if [ -z "$_giv_is" ]; then _giv_st=not-installed
        elif [ "$_giv_is" = "$_giv_ps" ]; then _giv_st=current
        else _giv_st=different; fi
    fi
    if [ "${_GUARD_JSON:-0}" = 1 ]; then
        printf '{"status":"%s","installedSha256":"%s","publishedSha256":"%s","autoUpgrade":false,"autoInstall":false}\n' \
            "$(_guard_env_json_string "$_giv_st")" "$(_guard_env_json_string "$_giv_is")" "$(_guard_env_json_string "$_giv_ps")"
    else
        cli_section "OpenClash Guard version check"
        cli_kv installed.sha256 "${_giv_is:-not-installed}"; cli_kv published.sha256 "${_giv_ps:-unavailable}"
        cli_kv status "$_giv_st"; cli_warn "$_GUARD_INSTALL_VERSION_WARNING"
    fi
    [ "$_giv_st" != unavailable ]
}

_guard_install_write() {
    _giw_d=$1; _giw_m=${2:-0644}
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && { printf 'would write %s\n' "$_giw_d"; cat >/dev/null; return 0; }
    _giw_dir=$(dirname "$_giw_d"); mkdir -p "$_giw_dir"
    _giw_t=$(file_mktemp "$_giw_dir") || return 1
    cat > "$_giw_t" || { rm -f "$_giw_t"; return 1; }
    chmod "$_giw_m" "$_giw_t"
    if [ -f "$_giw_d" ] && cmp -s "$_giw_d" "$_giw_t"; then
        chmod "$_giw_m" "$_giw_d"; rm -f "$_giw_t"; return 0
    fi
    file_atomic_replace "$_giw_d" "$_giw_t" || { rm -f "$_giw_t"; return 1; }
    chmod "$_giw_m" "$_giw_d"; rm -f "$_giw_t"
}

_guard_install_copy() {
    [ -f "$1" ] || return 1
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && { printf 'would copy %s -> %s\n' "$1" "$2"; return 0; }
    mkdir -p "$(dirname "$2")"
    if [ -f "$2" ] && cmp -s "$1" "$2"; then chmod "${3:-0644}" "$2"; return 0; fi
    file_atomic_replace "$2" "$1" || return $?
    chmod "${3:-0644}" "$2"
}

_guard_install_self() {
    _gis_d=$(_guard_install_bin)
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && { printf 'would install %s\n' "$_gis_d"; return 0; }
    mkdir -p "$(dirname "$_gis_d")"
    _gis_src=${GUARD_SELF_PATH:-$0}
    if [ -f "$_gis_src" ] && guard_distribution_validate_bundle "$_gis_src"; then
        if [ -f "$_gis_d" ] && cmp -s "$_gis_src" "$_gis_d"; then chmod 0755 "$_gis_d"; return 0; fi
        file_atomic_replace "$_gis_d" "$_gis_src" || return $?; chmod 0755 "$_gis_d"; return 0
    fi
    cli_info "script is running from stdin; fetching the verified published bundle"
    guard_distribution_fetch_bundle "$_gis_d" auto || { cli_error "unable to install a verified OpenClash Guard bundle"; return 1; }
}

_guard_install_script() { { printf '%s%s\n' '#!' "${2:-/bin/sh}"; printf '%s' "$3"; } | _guard_install_write "$1" 0755; }

_guard_install_hooks() {
    _gih_b=$(_guard_install_bin)
    _guard_install_script "$(_guard_install_init)" "/bin/sh /etc/rc.common" "# OpenClash Guard boot reconcile and fixed-interval rule sync.
USE_PROCD=1
START=99
STOP=10
PROG=${_gih_b}

start_service() {
	\"\$PROG\" reconcile
	procd_open_instance rules-sync
	procd_set_param command \"\$PROG\" rules sync watch
	procd_set_param env GUARD_RULES_ALLOW_WATCH=1
	procd_set_param respawn 3600 5 5
	procd_close_instance
}

reload_service() {
	\"\$PROG\" reconcile
	\"\$PROG\" rules sync run || true
}

stop_service() {
	\"\$PROG\" --yes remove || true
}
"
    _gih_r="# Re-apply owned table. Does not enable OpenClash.
[ -x ${_gih_b} ] || exit 0
${_gih_b} reconcile
"
    _guard_install_script "$(_guard_install_hotplug)" "/bin/sh" "# fw4/firewall reload hook.
${_gih_r}"
    _guard_install_script "$(_guard_install_fw4)" "/bin/sh" "# fw4 include.
${_gih_r}"
    _guard_install_script "$(_guard_install_oc_hook)" "/bin/sh" "# Observe OpenClash restart.
${_gih_r}"
    _gih_oc="$(_guard_install_root)/etc/openclash"
    [ -d "$_gih_oc" ] && _guard_install_script "${_gih_oc}/openclash-guard-hook.sh" "/bin/sh" \
        "# Legacy drop-in observer; lifecycle wiring uses OpenClash's documented custom firewall hook.
${_gih_r}" || true
}

_guard_install_register_fw4_include() {
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && { printf 'would register firewall.openclash_guard -> %s\n' "$(_guard_install_fw4)"; return 0; }
    command -v uci >/dev/null 2>&1 || return 127
    uci_set firewall.openclash_guard include
    uci_set firewall.openclash_guard.type script
    uci_set firewall.openclash_guard.path "$(_guard_install_fw4)"
    uci_set firewall.openclash_guard.enabled 1
    uci_commit_if_changed firewall
}

_guard_install_wire_openclash_hook() {
    [ -d "$(_guard_install_root)/etc/openclash" ] || return 0
    _giw_f=$(_guard_install_oc_custom_hook); _giw_t=$(_guard_install_oc_hook)
    _giw_c="[ -x \"$_giw_t\" ] && \"$_giw_t\""
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && { printf 'would manage OpenClash lifecycle block in %s\n' "$_giw_f"; return 0; }
    mkdir -p "$(dirname "$_giw_f")"
    if [ -f "$_giw_f" ]; then
        _giw_b=$(grep -Fxc "$_GUARD_INSTALL_OC_BEGIN" "$_giw_f" 2>/dev/null || true)
        _giw_e=$(grep -Fxc "$_GUARD_INSTALL_OC_END" "$_giw_f" 2>/dev/null || true)
        [ "$_giw_b" -eq "$_giw_e" ] && [ "$_giw_b" -le 1 ] || {
            cli_error "refusing to modify malformed OpenClash Guard managed block in $_giw_f"; return 1
        }
        [ "$_giw_b" -eq 1 ] && grep -Fqx "$_giw_c" "$_giw_f" >/dev/null 2>&1 && { chmod 0755 "$_giw_f"; return 0; }
    fi
    _giw_s=$(file_mktemp) && _giw_cand=$(file_mktemp) || { rm -f "${_giw_s:-}" "${_giw_cand:-}"; return 1; }
    if [ -f "$_giw_f" ]; then
        _GIB=$_GUARD_INSTALL_OC_BEGIN _GIE=$_GUARD_INSTALL_OC_END awk '
            BEGIN { begin = ENVIRON["_GIB"]; end = ENVIRON["_GIE"] }
            $0 == begin { skip=1; next }
            $0 == end { skip=0; next }
            !skip { print }
        ' "$_giw_f" > "$_giw_s"
    else
        printf '%s%s\n\n%s\n' '#!' '/bin/sh' 'exit 0' > "$_giw_s"
    fi
    _GIB=$_GUARD_INSTALL_OC_BEGIN _GIC=$_giw_c _GIE=$_GUARD_INSTALL_OC_END awk '
        BEGIN { b=ENVIRON["_GIB"]; c=ENVIRON["_GIC"]; e=ENVIRON["_GIE"] }
        !ins && $0 ~ /^[[:space:]]*exit[[:space:]]+0[[:space:]]*$/ { print b; print c; print e; print ""; ins=1 }
        { print }
        END { if (!ins) { print ""; print b; print c; print e } }
    ' "$_giw_s" > "$_giw_cand"
    _guard_install_write "$_giw_f" 0755 < "$_giw_cand" || { rm -f "$_giw_s" "$_giw_cand"; return 1; }
    rm -f "$_giw_s" "$_giw_cand"
}

_guard_install_unwire_openclash_hook() {
    _giu_f=$(_guard_install_oc_custom_hook); [ -f "$_giu_f" ] || return 0
    _giu_b=$(grep -Fxc "$_GUARD_INSTALL_OC_BEGIN" "$_giu_f" 2>/dev/null || true)
    _giu_e=$(grep -Fxc "$_GUARD_INSTALL_OC_END" "$_giu_f" 2>/dev/null || true)
    [ "$_giu_b" -eq 0 ] && [ "$_giu_e" -eq 0 ] && return 0
    [ "$_giu_b" -eq 1 ] && [ "$_giu_e" -eq 1 ] || { cli_warn "preserving malformed OpenClash custom firewall hook: $_giu_f"; return 1; }
    _giu_t=$(file_mktemp) || return 1
    _GIB=$_GUARD_INSTALL_OC_BEGIN _GIE=$_GUARD_INSTALL_OC_END awk '
        $0 == ENVIRON["_GIB"] { skip=1; next } $0 == ENVIRON["_GIE"] { skip=0; next } !skip { print }
    ' "$_giu_f" > "$_giu_t"
    _guard_install_write "$_giu_f" 0755 < "$_giu_t" || { rm -f "$_giu_t"; return 1; }
    rm -f "$_giu_t"
}

_guard_install_unregister_lifecycle() {
    _giul=0; _guard_install_unwire_openclash_hook || _giul=1
    if command -v uci >/dev/null 2>&1; then
        uci_delete firewall.openclash_guard.enabled; uci_delete firewall.openclash_guard.path
        uci_delete firewall.openclash_guard.type; uci_delete firewall.openclash_guard
        uci_commit_if_changed firewall || _giul=1
    fi
    return "$_giul"
}

_guard_install_policy_files() {
    _gip_p=${_GUARD_PREFLIGHT_POLICY_FILE:-${GUARD_POLICY_FILE:-}}
    _gip_t=${_GUARD_PREFLIGHT_TEMPLATES_FILE:-${GUARD_TEMPLATES_SOURCE:-}}
    if [ -n "$_gip_p" ] && [ -f "$_gip_p" ]; then
        _gip_d=$(_guard_install_etc)/openclash-guard.json
        _guard_install_copy "$_gip_p" "$_gip_d" 0644 || return $?
        [ "${GUARD_DRY_RUN:-0}" = 1 ] || GUARD_POLICY_FILE=$_gip_d
    fi
    [ -n "$_gip_t" ] || [ -z "$_gip_p" ] || { _gip_sib=$(dirname "$_gip_p")/openclash-guard-templates.json; [ -f "$_gip_sib" ] && _gip_t=$_gip_sib || true; }
    [ -n "$_gip_t" ] || [ -z "${GUARD_TEMPLATES_FILE:-}" ] || [ ! -f "$GUARD_TEMPLATES_FILE" ] || _gip_t=$GUARD_TEMPLATES_FILE
    if [ -n "$_gip_t" ] && [ -f "$_gip_t" ]; then
        _gip_td="$(_guard_install_etc)/openclash-guard-templates.json"
        _guard_install_copy "$_gip_t" "$_gip_td" 0644 || return $?
        [ "${GUARD_DRY_RUN:-0}" = 1 ] || GUARD_TEMPLATES_FILE=$_gip_td
    fi
}

_guard_install_render_observations() {
    printf '{"schemaVersion":1,"detectedAt":"%s","dns":{"backend":"%s","domainSetBackend":"%s"},"direct":{"region":"%s","reason":"%s"},"proxy":{"region":"%s","healthy":%s,"route":"%s","reason":"%s"},"templates":[' \
        "$(_guard_env_json_string "$1")" "$(_guard_env_json_string "$_GUARD_DNS_BACKEND")" \
        "$(_guard_env_json_string "$_GUARD_DNS_DOMAIN_SET")" "$(_guard_env_json_string "$_GUARD_NET_DIRECT_REGION")" \
        "$(_guard_env_json_string "${_GUARD_PREFLIGHT_DIRECT_REASON:-}")" "$(_guard_env_json_string "$_GUARD_PROXY_REGION")" \
        "$(_guard_env_json_bool "$_GUARD_PROXY_HEALTHY")" "$(_guard_env_json_string "${_GUARD_GEO_ROUTE:-}")" \
        "$(_guard_env_json_string "${_GUARD_PREFLIGHT_PROXY_REASON:-}")"
    _f=1; for _id in ${_GUARD_PREFLIGHT_TEMPLATE_IDS:-}; do
        [ -n "$_id" ] || continue; [ "$_f" = 1 ] && _f=0 || printf ','; printf '"%s"' "$(_guard_env_json_string "$_id")"
    done
    printf ']}\n'
}

_guard_install_write_observations() {
    _giwo_d=$(_guard_install_observations)
    [ "${GUARD_DRY_RUN:-0}" = 1 ] && { printf 'would write %s\n' "$_giwo_d"; return 0; }
    mkdir -p "$(dirname "$_giwo_d")"; _giwo_t=$(file_mktemp "$(dirname "$_giwo_d")") || return 1
    _giwo_dt=; [ -f "$_giwo_d" ] && json_load "$_giwo_d" >/dev/null 2>&1 && _giwo_dt=$(json_get "$_giwo_d" detectedAt 2>/dev/null) || _giwo_dt=
    : "${_giwo_dt:=$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
    _guard_install_render_observations "$_giwo_dt" > "$_giwo_t"
    json_load "$_giwo_t" || { rm -f "$_giwo_t"; return 1; }
    if [ -f "$_giwo_d" ] && cmp -s "$_giwo_d" "$_giwo_t"; then rm -f "$_giwo_t"; return 0; fi
    _guard_install_render_observations "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$_giwo_t"
    _rc=0; file_atomic_replace "$_giwo_d" "$_giwo_t" || _rc=$?; rm -f "$_giwo_t"
    [ "$_rc" = 0 ] && json_cache_clear
    return "$_rc"
}

guard_cmd_install() {
    _gim=auto; _giu=; _gik=; _gid=; _gig=; _gic=; _gicv=0
    while [ "$#" -gt 0 ]; do
        case $1 in
            --mode) _gim=$2; shift 2 ;; --policy-url) _giu=$2; shift 2 ;;
            --enable-kill-switch) _gik=1; shift ;; --disable-kill-switch) _gik=0; shift ;;
            --enable-dns-kill-switch) _gid=1; shift ;; --disable-dns-kill-switch) _gid=0; shift ;;
            --enable-gaming-bypass) _gig=1; shift ;; --disable-gaming-bypass) _gig=0; shift ;;
            --gaming-client) _gic="${_gic} $2"; shift 2 ;; --no-refresh) shift ;;
            --check-version) _gicv=1; shift ;; --yes|-y) cli_set_assume_yes 1; shift ;;
            --dry-run) GUARD_DRY_RUN=1; shift ;; --json) _GUARD_JSON=1; shift ;;
            *) cli_die "unknown install option: $1" 2 ;;
        esac
    done
    [ "$_gicv" = 1 ] && { _guard_install_check_version; return $?; }
    case $_gim in auto|strict|manual) ;; *) cli_error "invalid --mode: $_gim (auto|strict|manual)"; return 2 ;; esac
    guard_preflight_require_stage || return $?
    _gik=${_gik:-1}; _gid=${_gid:-0}; _gig=${_gig:-1}
    guard_ctx_ensure_env
    if [ -f "$(_guard_policy_default_path)" ]; then
        guard_policy_load "$(_guard_policy_default_path)" 2>/dev/null || true
        [ -n "${_GUARD_NET_DIRECT_REGION:-}" ] || { guard_geo_detect_direct >/dev/null 2>&1 || true; _GUARD_NET_DIRECT_REGION=$(guard_geo_cached_country direct 2>/dev/null) || _GUARD_NET_DIRECT_REGION=; }
    fi
    if [ "$_GUARD_JSON" != 1 ]; then
        cli_section "OpenClash Guard Setup"
        cli_section "Environment"
        cli_kv "OpenWrt/fw4" "$(guard_env_get nft.available)"; cli_kv "OpenClash" "$(guard_env_get openclash.running)"
        cli_kv "DNS backend" "$(guard_env_get dns.backend)"; cli_kv "dnsmasq DNS" "$(guard_env_get dns.dnsmasqEnabled)"
        cli_kv "Direct region" "$(guard_env_get network.directRegion)"; cli_kv "Gaming clients" "$(guard_env_get gaming.clients.count)"
        printf '\n'; cli_section "Proposed policy"
        cli_kv "Global kill switch" "$([ "$_gik" = 1 ] && printf enabled || printf disabled)"
        cli_kv "AI service guard" enabled
        cli_kv "Gaming UDP bypass" "$([ "$_gig" = 1 ] && printf scoped || printf disabled)"
        cli_kv "DNS kill switch" "$([ "$_gid" = 1 ] && printf enabled || printf disabled)"
        cli_kv "Policy refresh" enabled; printf '\n'
        if [ -f "$(_guard_template_catalog_path)" ]; then
            GUARD_TEMPLATES_FILE=${GUARD_TEMPLATES_FILE:-$(_guard_template_catalog_path)}
            if _gienv=$(_guard_template_env_file); then
                _giids=$(guard_template_matches "$GUARD_TEMPLATES_FILE" "$_gienv") || _giids=; rm -f "$_gienv"
                if [ -n "$_giids" ]; then
                    cli_section "Suggested Templates"
                    for _id in $_giids; do [ -n "$_id" ] && { printf '\n'; _guard_template_print_one "$GUARD_TEMPLATES_FILE" "$_id" 0; }; done
                    printf '\n'; cli_info "suggestions are not auto-applied"
                fi
            fi
        fi
    fi
    [ "${GUARD_DRY_RUN:-0}" = 1 ] || cli_confirm "Provision the complete OpenClash Guard runtime?" || {
        cli_error "refusing to install without confirmation (pass --yes)"; return 1
    }
    _guard_install_self && _guard_install_policy_files && _guard_install_hooks || return $?
    _guard_install_register_fw4_include && _guard_install_wire_openclash_hook || return $?
    guard_rules_init || return $?
    guard_intent_ensure_sections || return $?
    _guard_template_set openclash_guard.main.enabled 1; _guard_template_set openclash_guard.main.mode "$_gim"
    _guard_template_set openclash_guard.main.kill_switch "$_gik"; _guard_template_set openclash_guard.main.dns_kill_switch "$_gid"
    _guard_template_set openclash_guard.main.dns_ownership preserve; _guard_template_set openclash_guard.main.policy_refresh 1
    [ -z "$_giu" ] || _guard_template_set openclash_guard.main.policy_url "$_giu"
    _guard_template_set openclash_guard.udp.enabled "$_gig"; _guard_template_set openclash_guard.udp.blanket_udp_bypass 0
    _guard_template_set openclash_guard.udp.protect_udp_443 1
    if [ -n "$_gic" ]; then
        if [ "${GUARD_DRY_RUN:-0}" = 1 ]; then for _c in $_gic; do [ -n "$_c" ] && printf 'would add_list openclash_guard.udp.src_ip=%s\n' "$_c"; done
        else uci_delete openclash_guard.udp.src_ip; for _c in $_gic; do [ -n "$_c" ] && uci_add_list openclash_guard.udp.src_ip "$_c"; done; fi
    fi
    [ "${GUARD_DRY_RUN:-0}" = 1 ] || uci_commit_if_changed openclash_guard || return $?
    _guard_install_write_observations || return $?
    if [ "${GUARD_DRY_RUN:-0}" = 1 ]; then
        printf 'would enable %s\n' "$(_guard_install_init)"; cli_info "dry-run: install not written"; return 0
    fi
    if _gies=$(_guard_install_service_control); then
        [ -x "$_gies" ] || { cli_error "Guard service control is missing: $_gies"; return 1; }
        "$_gies" enabled >/dev/null 2>&1 || "$_gies" enable
    else cli_info "service enable deferred for prefixed installation"; fi
    _guard_distribution_record "$_GUARD_PREFLIGHT_SOURCE" "$_GUARD_PREFLIGHT_POLICY_URL" "$_GUARD_PREFLIGHT_TEMPLATES_URL" 1 || return $?
    guard_install_validate || { cli_error "Setup validation failed: $_GUARD_SETUP_INVALID_REASON"; return 1; }
    _gi_ov=$(_guard_overlay_hook_path)
    if [ -f "$_gi_ov" ]; then
        if cli_confirm "Activate the four staged Custom rule-provider slots through OpenClash's documented hook?"; then
            guard_overlay_activate --yes || { cli_error "setup completed, but rule activation failed safely; staged rules are not active"; return 1; }
        else cli_warn "rules are staged, not yet active; run 'openclash-guard rules activate --yes'"; fi
    else cli_warn "rules are staged, not yet active; OpenClash custom-overwrite hook was not found at $_gi_ov"; fi
    cli_success "setup complete; runtime is valid and not yet applied"
}

_guard_install_rm_owned() {
    [ -e "$1" ] || return 0
    if [ -n "${2:-}" ] && ! grep -F "$2" "$1" >/dev/null 2>&1 && { [ -z "${3:-}" ] || ! grep -F "$3" "$1" >/dev/null 2>&1; }; then
        cli_warn "preserving modified file not recognized as Guard-owned: $1"; return 0
    fi
    rm -f "$1"
}

guard_cmd_uninstall() {
    _gun_p=0
    while [ "$#" -gt 0 ]; do
        case $1 in --yes|-y) cli_set_assume_yes 1; shift ;; --purge-rules) _gun_p=1; shift ;; *) cli_error "unknown uninstall option: $1"; return 2 ;; esac
    done
    [ "$_gun_p" = 1 ] && _gun_m="Uninstall OpenClash Guard and permanently delete staged rule data?" || \
        _gun_m="Uninstall OpenClash Guard and preserve staged rule data?"
    cli_confirm "$_gun_m" || { cli_error "refusing to uninstall without confirmation (pass --yes)"; return 1; }
    _gun_rc=0
    guard_overlay_deactivate --yes || {
        cli_error "uninstall stopped before removing the Guard runtime because the managed overlay could not be removed safely"; return 1
    }
    guard_cmd_remove || _gun_rc=1
    if _gisd=$(_guard_install_service_control) && [ -x "$_gisd" ]; then
        "$_gisd" stop >/dev/null 2>&1 || true
        "$_gisd" enabled >/dev/null 2>&1 && { "$_gisd" disable || _gun_rc=1; }
    fi
    _guard_install_unregister_lifecycle || _gun_rc=1
    if command -v uci >/dev/null 2>&1; then
        for _u in openclash_guard.main.enabled openclash_guard.main.mode openclash_guard.main.kill_switch \
            openclash_guard.main.dns_kill_switch openclash_guard.main.dns_ownership openclash_guard.main.policy_refresh \
            openclash_guard.main.policy_url openclash_guard.udp.enabled openclash_guard.udp.blanket_udp_bypass \
            openclash_guard.udp.protect_udp_443 openclash_guard.udp.src_ip openclash_guard.main openclash_guard.udp; do
            uci_delete "$_u"
        done
        uci_commit_if_changed openclash_guard || _gun_rc=1
    fi
    _guard_install_rm_owned "$(_guard_install_hotplug)" "# fw4/firewall reload hook." || _gun_rc=1
    _guard_install_rm_owned "$(_guard_install_fw4)" "# fw4 include." || _gun_rc=1
    _guard_install_rm_owned "$(_guard_install_oc_hook)" "# Observe OpenClash restart." || _gun_rc=1
    _guard_install_rm_owned "$(_guard_install_init)" "# OpenClash Guard boot reconcile" || _gun_rc=1
    _guard_install_rm_owned "$(_guard_install_root)/etc/openclash/openclash-guard-hook.sh" "# Legacy drop-in observer;" "# Drop-in observer." || _gun_rc=1
    for _f in "$(_guard_install_bin)" "$(_guard_install_etc)/openclash-guard.json" \
        "$(_guard_install_etc)/openclash-guard-templates.json" "$(_guard_install_observations)" "$(_guard_distribution_state_path)"; do
        _guard_install_rm_owned "$_f" || _gun_rc=1
    done
    if [ "$_gun_p" = 1 ]; then guard_rules_purge || _gun_rc=1
    else cli_info "preserved staged rule data under $(_guard_overlay_provider_root | sed 's,/providers$,,')"; fi
    rmdir "$(_guard_install_etc)/backups" "$(_guard_install_etc)" "$(_guard_install_root)/usr/lib/openclash-guard" 2>/dev/null || true
    [ "$_gun_rc" -eq 0 ] || { cli_error "uninstall completed with cleanup errors"; return "$_gun_rc"; }
    [ "$_gun_p" = 1 ] && cli_success "OpenClash Guard uninstalled; staged rule data deleted" || cli_success "OpenClash Guard uninstalled; staged rule data preserved"
}
# END MODULE: guard-install

# BEGIN MODULE: guard-menu
# Interactive /dev/tty frontend over guard command functions.
# Prefix: guard_menu_
_guard_menu_val() { [ -n "${1:-}" ] && printf '%s\n' "$1" | tr 'a-z' 'A-Z' || printf 'unknown\n'; }

_guard_menu_environment() {
    _gmd=$_GUARD_DNS_BACKEND
    [ "$_gmd" = adguardhome ] && _gmd="AdGuard Home"
    [ "$_gmd" = none ] && _gmd=unknown
    [ "$_GUARD_PREFLIGHT_SETUP_VALID" = 1 ] && _gmg=valid || _gmg=uninitialized
    _gmt=$(printf '%s' "$_GUARD_PREFLIGHT_TEMPLATE_IDS" | tr '\n' ' ')
    : "${_gmt:=none}"
    cli_section "OpenClash Guard"
    printf '\nDetected environment\n'
    cli_kv "  OpenClash" "installed=$_GUARD_OC_INSTALLED enabled=$_GUARD_OC_ENABLED running=$_GUARD_OC_RUNNING healthy=$_GUARD_OC_HEALTHY"
    cli_kv "  DNS backend / ownership" "$_gmd / $_GUARD_DNS_DOMAIN_SET"
    cli_kv "  Direct region" "$(_guard_menu_val "$_GUARD_NET_DIRECT_REGION")"
    [ -n "$_GUARD_NET_DIRECT_REGION" ] || cli_kv "    Reason" "$_GUARD_PREFLIGHT_DIRECT_REASON"
    cli_kv "  Proxy region" "$(_guard_menu_val "$_GUARD_PROXY_REGION")"
    [ -n "$_GUARD_PROXY_REGION" ] || cli_kv "    Reason" "$_GUARD_PREFLIGHT_PROXY_REASON"
    cli_kv "  Proxy health" "$_GUARD_PROXY_HEALTHY"
    cli_kv "  Routing capability" "${_GUARD_GEO_ROUTE:-unavailable}"
    cli_kv "  Guard runtime" "$_gmg"
    [ "$_GUARD_PREFLIGHT_SETUP_VALID" = 1 ] || cli_kv "    Reason" "$_GUARD_PREFLIGHT_SETUP_REASON"
    cli_kv "  Runtime source" "$(guard_runtime_source)"
    [ -n "$_GUARD_PREFLIGHT_SOURCE" ] || cli_kv "    Reason" "$_GUARD_PREFLIGHT_SOURCE_REASON"
    cli_kv "  Distribution provenance" "$(_guard_distribution_selected_or_none)"
    cli_kv "  Matching templates" "$_gmt"
    [ -n "$_GUARD_PREFLIGHT_TEMPLATE_IDS" ] || cli_kv "    Reason" "$_GUARD_PREFLIGHT_TEMPLATE_REASON"
}

_guard_menu_setup() {
    _guard_dispatch install || return $?
    guard_preflight_run
    [ "$_GUARD_PREFLIGHT_SETUP_VALID" = 1 ] || { cli_error "Setup returned without a valid runtime: $_GUARD_PREFLIGHT_SETUP_REASON"; return 1; }
    if cli_confirm "Setup is valid. Apply / reconcile now?"; then _guard_dispatch reconcile || return $?; guard_preflight_run
    else cli_info "Setup is valid; Apply remains pending"; fi
}

_guard_menu_confirm_dispatch() {
    _gmp=$1; shift
    cli_confirm "$_gmp" || { cli_warn "aborted"; return 1; }
    _guard_dispatch "$@"
}

guard_menu() {
    guard_preflight_run
    while :; do
        printf '\n'; _guard_menu_environment; printf '\nActions\n'
        if [ "$_GUARD_PREFLIGHT_SETUP_VALID" = 1 ]; then
            printf '%s\n' "  1. Refresh runtime assets    [mutating]" "  2. Apply / reconcile         [mutating]" \
                "  3. Status                    [read-only]" "  4. Doctor                    [read-only]" \
                "  5. Remove firewall rules     [mutating]" "  6. Health check              [read-only]" \
                "  7. List staged custom rules  [read-only]" "  8. Uninstall Guard           [mutating]" "  0. Exit"
        else
            printf '%s\n' "  1. Setup                     [mutating]" "  2. Status                    [read-only]" \
                "  3. Doctor                    [read-only]" "  0. Exit"
        fi
        printf '\nSelect an action: ' >&2
        _gmc=$(cli_read_tty) || return 0
        printf '\n'
        if [ "$_GUARD_PREFLIGHT_SETUP_VALID" = 1 ]; then
            case $_gmc in
                1) _guard_menu_confirm_dispatch "Refresh the validated runtime assets?" refresh --source auto || true; guard_preflight_run || true ;;
                2) _guard_menu_confirm_dispatch "Apply OpenClash Guard firewall policy?" reconcile || true; guard_preflight_run || true ;;
                3) _guard_dispatch status || true ;; 4) _guard_dispatch doctor || true ;;
                5) _guard_dispatch remove || true; guard_preflight_run || true ;;
                6) _guard_dispatch health-check || true ;; 7) _guard_dispatch rules list || true ;;
                8) _guard_menu_confirm_dispatch "Uninstall OpenClash Guard and preserve staged rule data?" uninstall --yes && return 0 || true ;;
                0) return 0 ;; *) cli_warn "unknown menu choice: $_gmc" ;;
            esac
        else
            case $_gmc in
                1) _guard_menu_setup || true ;; 2) _guard_dispatch status || true ;;
                3) _guard_dispatch doctor || true ;; 0) return 0 ;; *) cli_warn "unknown menu choice: $_gmc" ;;
            esac
        fi
    done
}
# END MODULE: guard-menu

# BEGIN MODULE: guard-tunnel-health
# Read-only health probe for Guard-owned OpenClash classified tunnel egress.
# Prefix: guard_health_tunnel_
_GUARD_HEALTH_TUN_EXPECTED=0; _GUARD_HEALTH_TUN_STATE=inactive; _GUARD_HEALTH_TUN_MARK=
_GUARD_HEALTH_TUN_IFACES=; _GUARD_HEALTH_TUN_RULES=not-required; _GUARD_HEALTH_TUN_REASON=

_guard_health_tunnel_reset() {
    _GUARD_HEALTH_TUN_EXPECTED=0; _GUARD_HEALTH_TUN_STATE=inactive; _GUARD_HEALTH_TUN_MARK=
    _GUARD_HEALTH_TUN_IFACES=; _GUARD_HEALTH_TUN_RULES=not-required; _GUARD_HEALTH_TUN_REASON=
}

_guard_health_tunnel_fail() { _GUARD_HEALTH_TUN_STATE=failed; _GUARD_HEALTH_TUN_REASON=$1; return 1; }

guard_health_tunnel_probe() {
    _ght_m=${1:-}; _ght_ifs=${2:-}
    _GUARD_HEALTH_TUN_STATE=failed; _GUARD_HEALTH_TUN_REASON=; _GUARD_HEALTH_TUN_RULES=missing
    [ -n "$_ght_m" ] || { _guard_health_tunnel_fail generic-mark-unavailable; return $?; }
    [ -n "$_ght_ifs" ] || { _guard_health_tunnel_fail openclash-tun-interface-unavailable; return $?; }
    command -v nft >/dev/null 2>&1 || { _guard_health_tunnel_fail nft-unavailable; return $?; }
    if command -v nft_list_chain >/dev/null 2>&1; then
        _ght_list=$(nft_list_chain "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" forward 2>/dev/null) || { _guard_health_tunnel_fail guard-forward-unavailable; return $?; }
    else
        _ght_list=$(nft -a list chain "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" forward 2>/dev/null) || { _guard_health_tunnel_fail guard-forward-unavailable; return $?; }
    fi
    _ght_res=$(printf '%s\n' "$_ght_list" | \
        _GHT_PFX="$_GUARD_NFT_PREFIX" _GHT_MARK="$_ght_m" _GHT_IFS="$_ght_ifs" awk '
            function nmark(r, h) {
                h = tolower(r); sub(/^0x/, "", h)
                if (h !~ /^[0-9a-f]+$/ || length(h) > 8) return ""
                sub(/^0+/, "", h); return "0x" (h == "" ? "0" : h)
            }
            BEGIN {
                pfx=ENVIRON["_GHT_PFX"]; wanted=nmark(ENVIRON["_GHT_MARK"])
                mp="comment \"" pfx ":protected-udp\""; mk="comment \"" pfx ":kill-switch\""; mt="comment \"" pfx ":tunnel-egress\""
                ni=split(ENVIRON["_GHT_IFS"], ifs, /[[:space:]]+/)
            }
            {
                if (index($0, mp)) { pc++; if (pl == "") pl = NR }
                if (index($0, mk)) { kc++; if (kl == "") kl = NR }
                if (index($0, mt)) {
                    tc++; acc = ($0 ~ /(^|[[:space:]])accept([[:space:]]|$)/); val = ""
                    if (match($0, /meta mark 0x[0-9A-Fa-f]+/)) { val = nmark(substr($0, RSTART + 10, RLENGTH - 10)) }
                    for (i = 1; i <= ni; i++) if (ifs[i] != "" && index($0, "oifname \"" ifs[i] "\"")) {
                        ic[i]++
                        if (il[i] == "" && acc && wanted != "" && val == wanted) il[i] = NR
                    }
                }
            }
            END {
                if ((pc + 0) != 1) { print "malformed\tprotected-udp-anchor-invalid"; exit }
                if ((kc + 0) != 1) { print "malformed\tkill-switch-anchor-invalid"; exit }
                if (pl >= kl) { print "misordered\tguard-anchor-order-invalid"; exit }
                exp_n = 0
                for (i = 1; i <= ni; i++) {
                    if (ifs[i] == "") continue; exp_n++
                    if ((ic[i] + 0) == 0) { print "missing\tmissing-interface-" ifs[i]; exit }
                    if ((ic[i] + 0) != 1) { print "duplicate\tduplicate-interface-" ifs[i]; exit }
                    if (il[i] == "") { print "malformed\tmalformed-interface-" ifs[i]; exit }
                    if (il[i] <= pl || il[i] >= kl) { print "misordered\tmisordered-interface-" ifs[i]; exit }
                }
                if ((tc + 0) != exp_n) { print "unexpected\tunexpected-tunnel-egress-rule"; exit }
                print "present\t"
            }
        ')
    _ght_tab=$(printf '\t')
    IFS="$_ght_tab" read -r _GUARD_HEALTH_TUN_RULES _GUARD_HEALTH_TUN_REASON <<EOF
$_ght_res
EOF
    [ "$_GUARD_HEALTH_TUN_RULES" = present ] || { _GUARD_HEALTH_TUN_STATE=failed; return 1; }
    _GUARD_HEALTH_TUN_STATE=ready; return 0
}

guard_health_tunnel_assess() {
    _guard_health_tunnel_reset
    if command -v guard_ctx_ensure_env >/dev/null 2>&1; then guard_ctx_ensure_uci; guard_ctx_ensure_env
    else command -v guard_kill_read_uci >/dev/null 2>&1 && guard_kill_read_uci; guard_env_detect; fi
    [ "${_GUARD_OC_HEALTHY:-0}" = 1 ] || { _GUARD_HEALTH_TUN_REASON=openclash-unhealthy; return 0; }
    guard_policy_load "$(_guard_policy_default_path)" >/dev/null 2>&1 || { _GUARD_HEALTH_TUN_REASON=runtime-policy-unavailable; return 0; }
    guard_policy_refresh_state
    [ "${_GUARD_POLICY_ENFORCEMENT:-}" = reject ] || { _GUARD_HEALTH_TUN_REASON=fail-closed-policy-inactive; return 0; }
    [ "${_GUARD_NFT_AVAILABLE:-0}" = 1 ] || { _GUARD_HEALTH_TUN_REASON=nft-unavailable; return 0; }
    _ghta_m=$(_guard_kill_openclash_tunnel_mark 2>/dev/null) || _ghta_m=
    [ -n "$_ghta_m" ] || { _GUARD_HEALTH_TUN_REASON=generic-mark-unavailable; return 0; }
    _ghta_ifs=$(_guard_kill_openclash_tunnel_ifaces 2>/dev/null) || _ghta_ifs=
    [ -n "$_ghta_ifs" ] || { _GUARD_HEALTH_TUN_REASON=openclash-tun-interface-unavailable; return 0; }
    _GUARD_HEALTH_TUN_EXPECTED=1; _GUARD_HEALTH_TUN_MARK=$_ghta_m; _GUARD_HEALTH_TUN_IFACES=$_ghta_ifs
    guard_health_tunnel_probe "$_ghta_m" "$_ghta_ifs"
}
# END MODULE: guard-tunnel-health

# BEGIN MODULE: guard-health
# Read-only health probes for OpenClash Guard runtime state.
# Prefix: guard_health_
_GUARD_HEALTH_DP_EXPECTED=0; _GUARD_HEALTH_DP_STATE=inactive
_GUARD_HEALTH_DP_SOURCE_RULE=not-required; _GUARD_HEALTH_DP_DESTINATION_RULE=not-required
_GUARD_HEALTH_DP_REASON=

_guard_health_dataplane_reset() {
    _GUARD_HEALTH_DP_EXPECTED=0; _GUARD_HEALTH_DP_STATE=inactive
    _GUARD_HEALTH_DP_SOURCE_RULE=not-required; _GUARD_HEALTH_DP_DESTINATION_RULE=not-required; _GUARD_HEALTH_DP_REASON=
}

_guard_health_dataplane_fail() { _GUARD_HEALTH_DP_STATE=failed; _GUARD_HEALTH_DP_REASON=$1; return 1; }

guard_health_dataplane_probe() {
    _ghp_ns=${1:-0}; _ghp_nd=${2:-0}; _ghp_ndst=${3:-0}
    _GUARD_HEALTH_DP_STATE=failed; _GUARD_HEALTH_DP_REASON=
    _GUARD_HEALTH_DP_SOURCE_RULE=not-required; _GUARD_HEALTH_DP_DESTINATION_RULE=not-required
    command -v nft >/dev/null 2>&1 || { _guard_health_dataplane_fail nft-unavailable; return $?; }
    _ghp_list=$(nft_list_chain "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_TARGET_CHAIN" 2>/dev/null) || {
        _guard_health_dataplane_fail target-chain-unavailable; return $?; }
    if printf '%s\n' "$_ghp_list" | grep -F "jump $_GUARD_DATAPLANE_CHAIN" >/dev/null 2>&1 || \
       nft_chain_exists "$_GUARD_DATAPLANE_FAMILY" "$_GUARD_DATAPLANE_TABLE" "$_GUARD_DATAPLANE_CHAIN"; then
        _guard_health_dataplane_fail stale-legacy-dataplane; return $?
    fi
    _ghp_cap=$(guard_dataplane_capability_mark) || { _guard_health_dataplane_fail capability-mark-invalid; return $?; }
    _ghp_res=$(printf '%s\n' "$_ghp_list" | \
        _GH_ANC="${GUARD_OPENCLASH_UDP_ANCHOR:-jump openclash_upnp}" \
        _GH_CP="${_GUARD_DATAPLANE_COMMENT_PREFIX}" \
        _GH_SRC="ip saddr $(_guard_dataplane_src_set | sed 's/^/@/')" \
        _GH_PROT="udp dport != $(_guard_dataplane_protected_set | sed 's/^/@/')" \
        _GH_SP="udp sport $(_guard_dataplane_sport_set | sed 's/^/@/')" \
        _GH_DP="udp dport $(_guard_dataplane_dport_set | sed 's/^/@/')" \
        _GH_DST="ip daddr $(_guard_dataplane_dst_set | sed 's/^/@/')" \
        _GH_CAP="meta mark set $_ghp_cap" \
        _GH_NS="$_ghp_ns" _GH_ND="$_ghp_nd" _GH_NDST="$_ghp_ndst" \
        awk '
            function chk(req, cnt, line, anc, need_dst) {
                if (req != "1") return (cnt != 0 ? "unexpected" : "not-required")
                if (cnt == 0) return "missing"
                if (cnt != 1) return "duplicate"
                if (line == "") return "malformed"
                if (line >= anc) return "misordered"
                return "present"
            }
            BEGIN {
                anc=ENVIRON["_GH_ANC"]; cp=ENVIRON["_GH_CP"]; src=ENVIRON["_GH_SRC"]; prot=ENVIRON["_GH_PROT"]
                sp=ENVIRON["_GH_SP"]; dp=ENVIRON["_GH_DP"]; dst=ENVIRON["_GH_DST"]; cap=ENVIRON["_GH_CAP"]
                ns=ENVIRON["_GH_NS"]; nd=ENVIRON["_GH_ND"]; ndst=ENVIRON["_GH_NDST"]
                msrc=cp ":source"; mdst=cp ":destination"
            }
            {
                if (($0 ~ /ip protocol udp/ || $0 ~ /meta l4proto udp/) && $0 !~ /saddr|daddr|sport|dport|iifname|oifname/) {
                    if (a1 == "" && index($0, anc)) a1 = NR
                    if (a2 == "" && /meta l4proto udp/ && /meta mark set/) a2 = NR
                }
                hasdst = index($0, dst) > 0
                dmatch = (ndst == "1" ? hasdst : !hasdst)
                ret = ($0 ~ /(^|[[:space:]])return([[:space:]]|$)/)
                if (index($0, "comment \"" msrc "\"")) {
                    sc++
                    if (sl == "" && ret && dmatch && index($0, src) && index($0, prot) && index($0, sp) && index($0, cap)) sl = NR
                }
                if (index($0, "comment \"" mdst "\"")) {
                    dc++
                    if (dl == "" && ret && dmatch && index($0, src) && index($0, prot) && index($0, dp) && index($0, cap)) dl = NR
                }
            }
            END {
                a = (a1 != "" ? a1 : a2)
                if (a == "") { print "NOANC\tnot-required\tnot-required"; exit }
                print "OK\t" chk(ns, sc+0, sl, a, ndst) "\t" chk(nd, dc+0, dl, a, ndst)
            }
        ')
    _ghp_tab=$(printf '\t')
    IFS="$_ghp_tab" read -r _ghp_tag _GUARD_HEALTH_DP_SOURCE_RULE _GUARD_HEALTH_DP_DESTINATION_RULE <<EOF
$_ghp_res
EOF
    [ "$_ghp_tag" = "OK" ] || { _guard_health_dataplane_fail generic-udp-anchor-unavailable; return $?; }
    if { [ "$_GUARD_HEALTH_DP_SOURCE_RULE" != present ] && [ "$_GUARD_HEALTH_DP_SOURCE_RULE" != not-required ]; }; then
        _guard_health_dataplane_fail "source-rule-$_GUARD_HEALTH_DP_SOURCE_RULE"; return $?
    fi
    if { [ "$_GUARD_HEALTH_DP_DESTINATION_RULE" != present ] && [ "$_GUARD_HEALTH_DP_DESTINATION_RULE" != not-required ]; }; then
        _guard_health_dataplane_fail "destination-rule-$_GUARD_HEALTH_DP_DESTINATION_RULE"; return $?
    fi
    _GUARD_HEALTH_DP_STATE=ready; return 0
}

guard_health_dataplane_assess() {
    _guard_health_dataplane_reset
    if command -v guard_ctx_ensure_env >/dev/null 2>&1; then guard_ctx_ensure_uci; guard_ctx_ensure_env
    else command -v guard_game_read_uci >/dev/null 2>&1 && guard_game_read_uci; guard_env_detect; fi
    [ "$_GUARD_GAME_ENABLED" = 1 ] || { _GUARD_HEALTH_DP_REASON=gaming-bypass-disabled; return 0; }
    [ "${_GUARD_OC_HEALTHY:-0}" = 1 ] || { _GUARD_HEALTH_DP_REASON=openclash-unhealthy; return 0; }
    guard_policy_load "$(_guard_policy_default_path)" >/dev/null 2>&1 || { _GUARD_HEALTH_DP_REASON=runtime-policy-unavailable; return 0; }
    [ -n "$(guard_game_src_ips)" ] || { _GUARD_HEALTH_DP_REASON=no-trusted-gaming-clients; return 0; }
    _gha_sp=$(guard_game_udp_source_ports); _gha_dp=$(guard_game_safe_udp_destination_ports)
    [ -n "$_gha_sp" ] || [ -n "$_gha_dp" ] || { _GUARD_HEALTH_DP_REASON=no-directional-gaming-ports; return 0; }
    [ -n "$(guard_game_protected_udp_ports)" ] || { _GUARD_HEALTH_DP_REASON=protected-udp-metadata-unavailable; return 0; }
    _gha_cidrs=$(json_list "$_GUARD_POLICY_FILE" gaming.destinationCidrs 2>/dev/null) || _gha_cidrs=
    _GUARD_HEALTH_DP_EXPECTED=1
    guard_health_dataplane_probe "$([ -n "$_gha_sp" ] && printf 1 || printf 0)" \
        "$([ -n "$_gha_dp" ] && printf 1 || printf 0)" "$([ -n "$_gha_cidrs" ] && printf 1 || printf 0)"
}

guard_health_check_run() {
    _ghc_json=${_GUARD_JSON:-0}
    while [ "$#" -gt 0 ]; do
        case $1 in --json) _ghc_json=1; shift ;; *) cli_error "unknown health-check option: $1"; return 2 ;; esac
    done
    _ghc_valid=1; _ghc_reason=
    guard_install_validate || { _ghc_valid=0; _ghc_reason=$_GUARD_SETUP_INVALID_REASON; }
    _ghc_svc=$(_guard_install_service_state 2>/dev/null) || true; : "${_ghc_svc:=missing}"
    if [ "$_ghc_svc" = missing ] || [ "$_ghc_svc" = disabled ]; then
        _ghc_valid=0; : "${_ghc_reason:=Guard service is $_ghc_svc}"
    fi
    _ghc_ov=$(guard_overlay_activation)
    guard_health_dataplane_assess || { _ghc_valid=0; : "${_ghc_reason:=gaming DIRECT dataplane: $_GUARD_HEALTH_DP_REASON}"; }
    guard_health_tunnel_assess || { _ghc_valid=0; : "${_ghc_reason:=classified tunnel egress: $_GUARD_HEALTH_TUN_REASON}"; }
    if [ "$_ghc_json" = 1 ]; then
        [ "$_ghc_valid" = 1 ] && _bhv=true || _bhv=false
        [ -x "$(_guard_install_hotplug)" ] && [ -x "$(_guard_install_fw4)" ] && _bhf=true || _bhf=false
        [ "$_GUARD_HEALTH_DP_EXPECTED" = 1 ] && _bhde=true || _bhde=false
        [ "$_GUARD_HEALTH_TUN_EXPECTED" = 1 ] && _bhte=true || _bhte=false
        printf '{"healthy":%s,"service":"%s","firewallHooks":%s,"rules":{"activation":"%s","data":"preserved"},"dataplane":{"expected":%s,"state":"%s","sourceRule":"%s","destinationRule":"%s","reason":"%s"},"tunnelEgress":{"expected":%s,"state":"%s","mark":"%s","interfaces":"%s","rules":"%s","reason":"%s"},"reason":"%s"}\n' \
            "$_bhv" "$(_guard_env_json_string "$_ghc_svc")" "$_bhf" "$(_guard_env_json_string "$_ghc_ov")" \
            "$_bhde" "$(_guard_env_json_string "$_GUARD_HEALTH_DP_STATE")" "$(_guard_env_json_string "$_GUARD_HEALTH_DP_SOURCE_RULE")" \
            "$(_guard_env_json_string "$_GUARD_HEALTH_DP_DESTINATION_RULE")" "$(_guard_env_json_string "$_GUARD_HEALTH_DP_REASON")" \
            "$_bhte" "$(_guard_env_json_string "$_GUARD_HEALTH_TUN_STATE")" "$(_guard_env_json_string "$_GUARD_HEALTH_TUN_MARK")" \
            "$(_guard_env_json_string "$_GUARD_HEALTH_TUN_IFACES")" "$(_guard_env_json_string "$_GUARD_HEALTH_TUN_RULES")" \
            "$(_guard_env_json_string "$_GUARD_HEALTH_TUN_REASON")" "$(_guard_env_json_string "$_ghc_reason")"
    else
        cli_section "OpenClash Guard health check"
        cli_kv install "$([ "$_ghc_valid" = 1 ] && printf healthy || printf unhealthy)"
        cli_kv service "$_ghc_svc"
        cli_kv firewall.hotplug "$([ -x "$(_guard_install_hotplug)" ] && printf present || printf missing)"
        cli_kv firewall.fw4 "$([ -x "$(_guard_install_fw4)" ] && printf present || printf missing)"
        cli_kv rules.activation "$_ghc_ov"
        cli_kv gaming.dataplane.expected "$_GUARD_HEALTH_DP_EXPECTED"; cli_kv gaming.dataplane.state "$_GUARD_HEALTH_DP_STATE"
        cli_kv gaming.dataplane.sourceRule "$_GUARD_HEALTH_DP_SOURCE_RULE"; cli_kv gaming.dataplane.destinationRule "$_GUARD_HEALTH_DP_DESTINATION_RULE"
        [ -z "$_GUARD_HEALTH_DP_REASON" ] || cli_kv gaming.dataplane.reason "$_GUARD_HEALTH_DP_REASON"
        cli_kv tunnel.egress.expected "$_GUARD_HEALTH_TUN_EXPECTED"; cli_kv tunnel.egress.state "$_GUARD_HEALTH_TUN_STATE"
        [ -z "$_GUARD_HEALTH_TUN_MARK" ] || cli_kv tunnel.egress.mark "$_GUARD_HEALTH_TUN_MARK"
        [ -z "$_GUARD_HEALTH_TUN_IFACES" ] || cli_kv tunnel.egress.interfaces "$_GUARD_HEALTH_TUN_IFACES"
        cli_kv tunnel.egress.rules "$_GUARD_HEALTH_TUN_RULES"
        [ -z "$_GUARD_HEALTH_TUN_REASON" ] || cli_kv tunnel.egress.reason "$_GUARD_HEALTH_TUN_REASON"
        [ -z "$_ghc_reason" ] || cli_kv reason "$_ghc_reason"
    fi
    [ "$_ghc_valid" = 1 ]
}
# END MODULE: guard-health

# BEGIN MODULE: guard-main
# openclash-guard CLI: lifecycle, diagnostics, templates, geo, and custom rules.
_GUARD_JSON=0

guard_usage() {
    printf '%s\n' "usage: openclash-guard apply|reconcile|status|doctor [SERVICE]|health-check|refresh|remove|eval|template|install|uninstall|geo|rules [--json] [--yes] [--dry-run] [--policy-file FILE]"
}

_guard_prepare() {
    guard_ctx_ensure_env
    guard_policy_load "$(_guard_policy_default_path)" || return $?
    if [ -z "$_GUARD_NET_DIRECT_REGION" ]; then
        guard_geo_detect_direct >/dev/null 2>&1 || true
        _GUARD_NET_DIRECT_REGION=$(guard_geo_cached_country direct 2>/dev/null) || _GUARD_NET_DIRECT_REGION=
    fi
    if [ -z "$_GUARD_PROXY_REGION" ] && [ -n "${GUARD_GEO_ROUTE:-}" ]; then
        guard_geo_detect_route "$GUARD_GEO_ROUTE" >/dev/null 2>&1 || true
        _GUARD_PROXY_REGION=$(guard_geo_cached_country route "$GUARD_GEO_ROUTE" 2>/dev/null) || _GUARD_PROXY_REGION=
    fi
    guard_policy_refresh_state
}

_guard_prepare_readonly() {
    [ "${_GUARD_PREFLIGHT_COMPLETE:-0}" = 1 ] || guard_preflight_run
    _gpr_p=$(_guard_policy_default_path)
    [ -f "$_gpr_p" ] || [ ! -f "${_GUARD_PREFLIGHT_POLICY_FILE:-}" ] || _gpr_p=$_GUARD_PREFLIGHT_POLICY_FILE
    if guard_policy_load "$_gpr_p" >/dev/null 2>&1; then guard_policy_refresh_state; return 0; fi
    _GUARD_POLICY_STATE=uninitialized; _GUARD_POLICY_ENFORCEMENT=unavailable
    _GUARD_POLICY_STATE_REASON=runtime-policy-unavailable; _GUARD_POLICY_DEGRADED_COMPONENTS=
    return 1
}

_guard_require_setup_for_apply() {
    guard_install_validate >/dev/null 2>&1 && return 0
    if [ -n "${GUARD_POLICY_FILE:-}" ] && guard_policy_validate_file "$GUARD_POLICY_FILE" >/dev/null 2>&1 && \
       command -v uci >/dev/null 2>&1 && [ "$(uci_get_default openclash_guard.main.enabled 0 2>/dev/null || printf 0)" = 1 ]; then
        return 0
    fi
    cli_error "Apply is blocked until Setup validates: ${_GUARD_SETUP_INVALID_REASON:-runtime is incomplete}"
    return 1
}

_guard_write_batch() {
    : > "$1" || return $?
    {
        guard_kill_render || return $?
        guard_game_render || return $?
        guard_kill_render_final || return $?
    } >> "$1"
}

guard_cmd_reconcile() {
    [ "${_GUARD_PREFLIGHT_COMPLETE:-0}" = 1 ] || guard_preflight_run
    _guard_require_setup_for_apply && _guard_prepare || return $?
    [ "$_GUARD_NFT_AVAILABLE" = 1 ] || { cli_error "nft is required"; return 1; }
    guard_migrate_stale
    [ "$_GUARD_UCI_ENABLED" = 1 ] || { guard_kill_delete_table; cli_info "openclash-guard disabled"; return 0; }
    _grec_b=$(file_mktemp) || return $?
    nft_table_exists "$_GUARD_NFT_FAMILY" "$_GUARD_NFT_TABLE" && _GUARD_NFT_TABLE_EXISTS=1 || _GUARD_NFT_TABLE_EXISTS=0
    _grec_rc=0
    _guard_write_batch "$_grec_b" || _grec_rc=$?
    if [ "$_grec_rc" -eq 0 ]; then
        guard_kill_apply_batch "$_grec_b" || _grec_rc=$?
    fi
    rm -f "$_grec_b"
    [ "$_grec_rc" -eq 0 ] || return "$_grec_rc"
    cli_info "reconciled table $_GUARD_NFT_FAMILY $_GUARD_NFT_TABLE (state=$_GUARD_POLICY_STATE enforcement=$_GUARD_POLICY_ENFORCEMENT)"
}

guard_cmd_apply() { guard_cmd_reconcile; }

guard_cmd_remove() {
    cli_confirm "Remove openclash-guard nft table?" || { cli_warn "aborted"; return 1; }
    guard_ctx_ensure_env
    [ -f "$(_guard_policy_default_path)" ] && guard_policy_load "$(_guard_policy_default_path)" 2>/dev/null || true
    guard_migrate_stale; guard_kill_delete_table
    cli_info "removed openclash-guard table"
}

guard_cmd_refresh() {
    _grs=${GUARD_DISTRIBUTION_SOURCE:-auto}; _grb=${GUARD_POLICY_BASE_URL:-}; _gru=; _grtu=
    while [ "$#" -gt 0 ]; do
        case $1 in
            --source) _grs=$2; shift 2 ;; --base-url) _grb=$2; shift 2 ;;
            --policy-url) _gru=$2; shift 2 ;; --templates-url) _grtu=$2; shift 2 ;;
            *) cli_error "unknown refresh option: $1"; return 2 ;;
        esac
    done
    if [ -n "$_gru" ] || [ -n "$_grtu" ]; then
        [ -n "$_gru" ] && [ -n "$_grtu" ] || { cli_error "--policy-url and --templates-url must be supplied together"; return 2; }
        _grp=$(file_mktemp) && _grt=$(file_mktemp) || { rm -f "${_grp:-}" "${_grt:-}"; return 1; }
        if ! fetch_http "$_gru" "$_grp" || ! guard_policy_validate_file "$_grp" || \
           ! fetch_http "$_grtu" "$_grt" || ! guard_template_validate_file "$_grt"; then
            rm -f "$_grp" "$_grt"; cli_error "refresh failed; keeping the installed runtime pair"; return 1
        fi
        _GUARD_PREFLIGHT_POLICY_FILE=$_grp; _GUARD_PREFLIGHT_TEMPLATES_FILE=$_grt
        _GUARD_PREFLIGHT_POLICY_TEMP=1; _GUARD_PREFLIGHT_TEMPLATES_TEMP=1; _GUARD_PREFLIGHT_SOURCE=override
        _GUARD_PREFLIGHT_POLICY_URL=$_gru; _GUARD_PREFLIGHT_TEMPLATES_URL=$_grtu
    elif ! guard_preflight_stage_distribution "$_grs" "$_grb"; then
        cli_error "refresh failed; keeping the installed runtime pair: $_GUARD_PREFLIGHT_SOURCE_REASON"; return 1
    fi
    _gd=$(_guard_policy_default_path); _gdir=$(dirname "$_gd")
    [ -d "$_gdir" ] || { cli_error "policy directory missing: $_gdir"; return 1; }
    _gtd="$_gdir/openclash-guard-templates.json"
    if ! file_atomic_replace "$_gd" "$_GUARD_PREFLIGHT_POLICY_FILE" || ! file_atomic_replace "$_gtd" "$_GUARD_PREFLIGHT_TEMPLATES_FILE"; then
        cli_error "refresh failed while publishing the validated runtime pair"; return 1
    fi
    json_cache_clear; GUARD_POLICY_FILE=$_gd; GUARD_TEMPLATES_FILE=$_gtd
    guard_policy_validate_file "$_gd" && guard_template_validate_file "$_gtd" || { cli_error "published runtime pair failed post-write validation"; return 1; }
    _guard_distribution_record "$_GUARD_PREFLIGHT_SOURCE" "$_GUARD_PREFLIGHT_POLICY_URL" "$_GUARD_PREFLIGHT_TEMPLATES_URL" || return $?
    cli_success "runtime policy and template catalog refreshed; Apply remains pending"
}

guard_status_json_extra() {
    printf ',"runtime":{"source":"%s"},"distribution":{"selectedSource":"%s"},"rules":{"activation":"%s"},"firewall":{"table":"%s"}' \
        "$(_guard_env_json_string "$(guard_runtime_source)")" "$(_guard_env_json_string "$(_guard_distribution_selected_or_none)")" \
        "$(_guard_env_json_string "$(guard_overlay_activation)")" "$(_guard_env_json_string "$(guard_firewall_table_state)")"
}

guard_doctor_json_extra() {
    [ -n "${_guard_doctor_service:-}" ] || return 0
    printf ',"dependencies":{'; _f=1
    _deps=$(json_keys "$_GUARD_POLICY_FILE" "services.$_guard_doctor_service.dependencies" 2>/dev/null) || _deps=
    for _d in $_deps; do
        _base="services.$_guard_doctor_service.dependencies.$_d"
        _req=$(json_get "$_GUARD_POLICY_FILE" "$_base.required" 2>/dev/null) || _req=true; _st=PASS
        if [ "$_req" = true ]; then
            _h=$(json_get "${GUARD_DEPENDENCY_STATUS_FILE:-}" "$_base.healthy" 2>/dev/null) || _h=unknown
            _c=$(json_get "${GUARD_DEPENDENCY_STATUS_FILE:-}" "$_base.routeCompatible" 2>/dev/null) || _c=true
            if [ "$_h" = false ] || [ "$_c" = false ]; then _st=FAIL; elif [ "$_h" = unknown ]; then _st=UNKNOWN; fi
        fi
        [ "$_f" = 1 ] && _f=0 || printf ','
        printf '"%s":{"status":"%s","required":%s}' "$(_guard_env_json_string "$_d")" "$_st" "$_req"
    done
    printf '}'
}

guard_cmd_status() {
    _guard_prepare_readonly || true
    if [ "$_GUARD_JSON" = 1 ]; then
        _gsj=$(guard_env_json); printf '%s,' "${_gsj%?}"
        guard_policy_json_extra; guard_status_json_extra; guard_doctor_json_extra; printf '}\n'; return 0
    fi
    cli_section "openclash-guard status"
    for _k in openclash.installed openclash.enabled openclash.running openclash.healthy dns.backend dns.domainSetBackend \
        network.directRegion proxy.region proxy.route proxy.healthy gaming.clients.count nft.available; do
        cli_kv "$_k" "$(guard_env_get "$_k")"
        [ "$_k" = network.directRegion ] && [ -z "$_GUARD_NET_DIRECT_REGION" ] && cli_kv network.directRegionReason "$(guard_env_get network.directRegionReason)" || true
        [ "$_k" = proxy.region ] && [ -z "$_GUARD_PROXY_REGION" ] && cli_kv proxy.regionReason "$(guard_env_get proxy.regionReason)" || true
    done
    cli_kv state "$_GUARD_POLICY_STATE"
    [ -z "$_GUARD_POLICY_STATE_REASON" ] || cli_kv state.reason "$_GUARD_POLICY_STATE_REASON"
    [ -z "$_GUARD_POLICY_DEGRADED_COMPONENTS" ] || cli_kv state.degradedComponents "$_GUARD_POLICY_DEGRADED_COMPONENTS"
    cli_kv enforcement "$_GUARD_POLICY_ENFORCEMENT"; cli_kv firewall.table "$(guard_firewall_table_state)"
    cli_kv rules.activation "$(guard_overlay_activation)"; cli_kv runtime.source "$(guard_runtime_source)"
    cli_kv distribution.selectedSource "$(_guard_distribution_selected_or_none)"
}

guard_cmd_doctor() {
    _guard_doctor_service=
    while [ "$#" -gt 0 ]; do
        case $1 in --json) _GUARD_JSON=1; shift ;; --yes) shift ;;
            *) [ -z "$_guard_doctor_service" ] || { cli_error "unknown doctor option: $1"; return 2; }; _guard_doctor_service=$1; shift ;;
        esac
    done
    guard_cmd_status
    [ "$_GUARD_JSON" != 1 ] || return 0
    cli_section "doctor"
    for _k in dns.dnsmasqEnabled dns.dnsmasqRunning dns.adguardhomeEnabled dns.adguardhomeRunning; do cli_kv "$_k" "$(guard_env_get "$_k")"; done
    [ "$_GUARD_DNS_BACKEND" = adguardhome ] && cli_info "AdGuard Home owns DNS; dnsmasq will not be enabled, started, or restarted"
    [ "$_GUARD_DNS_DOMAIN_SET" = unavailable ] && guard_policy_needs_failclosed 2>/dev/null && \
        cli_warn "domain-set backend unavailable; fail-closed enforcement=reject (not fail-open)"
    cli_info "gaming bypass never matches protected UDP ports (including 443)"
    [ -n "$_guard_doctor_service" ] || return 0
    json_has "$_GUARD_POLICY_FILE" "services.$_guard_doctor_service" || { cli_error "unknown service: $_guard_doctor_service"; return 2; }
    cli_section "$_guard_doctor_service dependency check"
    _gdd=$(json_keys "$_GUARD_POLICY_FILE" "services.$_guard_doctor_service.dependencies" 2>/dev/null) || _gdd=
    [ -n "$_gdd" ] || { cli_info "no configured dependencies"; return 0; }
    for _d in $_gdd; do
        _b="services.$_guard_doctor_service.dependencies.$_d"
        _h_host=$(json_get "$_GUARD_POLICY_FILE" "$_b.host") || _h_host=
        _role=$(json_get "$_GUARD_POLICY_FILE" "$_b.role") || _role=
        _req=$(json_get "$_GUARD_POLICY_FILE" "$_b.required") || _req=false
        _rp=$(json_get "$_GUARD_POLICY_FILE" "$_b.routePolicy") || _rp=
        _pth=$(json_get "$_GUARD_POLICY_FILE" "$_b.path") || _pth=/
        _mg=$(json_get "$_GUARD_POLICY_FILE" "$_b.matcher.availableGranularity") || _mg=host
        _ms=$(json_get "$_GUARD_POLICY_FILE" "$_b.matcher.scopeExpansion") || _ms=false
        _st=PASS
        if [ "$_req" = true ]; then
            _hl=$(json_get "${GUARD_DEPENDENCY_STATUS_FILE:-}" "$_b.healthy" 2>/dev/null) || _hl=unknown
            _cp=$(json_get "${GUARD_DEPENDENCY_STATUS_FILE:-}" "$_b.routeCompatible" 2>/dev/null) || _cp=true
            if [ "$_hl" = false ] || [ "$_cp" = false ]; then _st=FAIL; elif [ "$_hl" = unknown ]; then _st=UNKNOWN; fi
        fi
        printf '  %s [%s] %s\n' "$_d" "$_st" "$_h_host"
        cli_kv role "$_role"; cli_kv required "$_req"; cli_kv routePolicy "$_rp"; cli_kv path "$_pth"; cli_kv matcher "$_mg"
        [ "$_ms" = true ] && cli_warn "host matcher broadens path scope; explicit approval required" || true
    done
}

guard_cmd_geo() {
    _s=${1:-}; [ "$#" -gt 0 ] && shift
    case $_s in
        direct) _guard_prepare_readonly || true; guard_geo_detect_direct ;;
        route)
            [ -n "${1:-}" ] || { cli_error "usage: openclash-guard geo route <id>"; return 2; }
            _guard_prepare_readonly || true
            [ -n "${_GUARD_GEO_PROXY_URL:-}" ] || guard_geo_discover_proxy_route || { cli_error "${_GUARD_GEO_ROUTE_REASON:-OpenClash proxy route is unavailable}"; return 1; }
            guard_geo_detect_route "$1"
            ;;
        *) printf '%s\n' "usage: openclash-guard geo direct|route <id>" >&2; return 2 ;;
    esac
}

guard_cmd_eval() {
    _es=; _epr=udp; _esp=; _edp=; _esr=; _eds=
    while [ "$#" -gt 0 ]; do
        case $1 in
            --service) _es=$2; shift 2 ;; --proto) _epr=$2; shift 2 ;; --sport) _esp=$2; shift 2 ;;
            --dport) _edp=$2; shift 2 ;; --src) _esr=$2; shift 2 ;; --dest) _eds=$2; shift 2 ;;
            *) cli_die "unknown eval option: $1" 2 ;;
        esac
    done
    _guard_prepare || return $?
    _ev=$(guard_policy_eval "$_es" "$_epr" "$_edp" "$_esr" "$_eds" "$_esp")
    if [ "$_GUARD_JSON" = 1 ]; then
        printf '{"verdict":"%s","service":"%s","proto":"%s","sport":"%s","dport":"%s","src":"%s","dest":"%s"}\n' \
            "$(_guard_env_json_string "$_ev")" "$(_guard_env_json_string "$_es")" "$(_guard_env_json_string "$_epr")" \
            "$(_guard_env_json_string "$_esp")" "$(_guard_env_json_string "$_edp")" "$(_guard_env_json_string "$_esr")" "$(_guard_env_json_string "$_eds")"
        return 0
    fi
    printf '%s\n' "$_ev"
}

_guard_cmd_needs_lock() {
    case $1 in
        status|doctor|health-check|eval|geo) return 1 ;;
        rules) case ${2:-} in list) return 1 ;; sync) case ${3:-} in list|watch) return 1 ;; esac ;; esac ;;
        template) [ "${2:-}" = apply ] || return 1 ;;
    esac
}

_guard_dispatch() {
    _gdisp_c=${1:-}; [ -n "$_gdisp_c" ] || return 2; shift
    _guard_cmd_needs_lock "$_gdisp_c" "${1:-}" "${2:-}" && { _guard_lock_acquire || return $?; }
    trap guard_ctx_cleanup EXIT INT TERM
    _gdisp_rc=0
    case $_gdisp_c in
        apply) guard_cmd_apply || _gdisp_rc=$? ;; reconcile) guard_cmd_reconcile || _gdisp_rc=$? ;;
        status) guard_cmd_status || _gdisp_rc=$? ;; doctor) guard_cmd_doctor "$@" || _gdisp_rc=$? ;;
        health-check) guard_health_check_run "$@" || _gdisp_rc=$? ;; refresh) guard_cmd_refresh "$@" || _gdisp_rc=$? ;;
        remove) guard_cmd_remove || _gdisp_rc=$? ;; eval) guard_cmd_eval "$@" || _gdisp_rc=$? ;;
        template) guard_cmd_template "$@" || _gdisp_rc=$? ;; install) guard_cmd_install "$@" || _gdisp_rc=$? ;;
        uninstall) guard_cmd_uninstall "$@" || _gdisp_rc=$? ;; geo) guard_cmd_geo "$@" || _gdisp_rc=$? ;;
        rules) guard_cmd_rules "$@" || _gdisp_rc=$? ;; *) guard_usage >&2; _gdisp_rc=2 ;;
    esac
    case $_gdisp_c in apply|reconcile|refresh|remove|install|uninstall|rules|template) guard_ctx_invalidate ;; esac
    _guard_lock_release; trap - EXIT INT TERM
    return "$_gdisp_rc"
}

main() {
    _GUARD_JSON=0; _gc=
    if [ "$#" -eq 0 ]; then
        cli_has_controlling_tty && { guard_menu; return $?; }
        cli_error "no controlling terminal; pass a subcommand for headless use"; guard_usage >&2; return 2
    fi
    while [ "$#" -gt 0 ]; do
        case $1 in
            --json) _GUARD_JSON=1; shift ;; --yes|-y) cli_set_assume_yes 1; shift ;; --dry-run) GUARD_DRY_RUN=1; shift ;;
            --policy-file) GUARD_POLICY_FILE=$2; shift 2 ;; -h|--help) guard_usage; return 0 ;;
            apply|reconcile|status|doctor|health-check|refresh|remove|eval|template|install|uninstall|geo|rules)
                [ -z "$_gc" ] || break; _gc=$1; shift ;;
            *) [ -n "$_gc" ] && break; cli_die "unknown argument: $1" 2 ;;
        esac
    done
    [ -n "$_gc" ] || { guard_usage >&2; return 2; }
    _guard_dispatch "$_gc" "$@"
}
# END MODULE: guard-main

main "$@"
