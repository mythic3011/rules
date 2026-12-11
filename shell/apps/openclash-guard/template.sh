#!/bin/sh
# Data-driven template matcher and apply. Detection never auto-applies.
# Prefix: guard_template_
set -eu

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
