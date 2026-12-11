#!/bin/sh
# Interactive and headless installer. Headless never prompts.
# Prefix: guard_install_
set -eu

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
