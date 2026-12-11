#!/bin/sh
# Guard-owned OpenClash custom-overwrite integration for staged rule providers.
# Prefix: guard_overlay_
set -eu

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
