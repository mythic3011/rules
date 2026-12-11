#!/bin/sh
# Read-only OpenClash Guard installation paths, service status, and setup validator.
# Prefix: guard_install_
set -eu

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
