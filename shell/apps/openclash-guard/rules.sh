#!/bin/sh
# Guard-owned local and remote custom-rule staging.
# Prefix: guard_rules_
set -eu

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
