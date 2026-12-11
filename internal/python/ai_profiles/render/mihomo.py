from __future__ import annotations

from .. import settings as _settings
from ..catalog import load_catalog
from ..common import indent, yaml_string, zh_hk
from ..dns import render_dns_config
from ..compiler import (
    compile_mihomo_profile,
    compile_rule_providers,
    compile_routing_entries,
    compile_service_routing,
    legacy_service_spec,
    service_auto_group_name,
    service_region_groups as compiled_service_region_groups,
)
from ..models import Catalog, MihomoProfilePlan, RoutingComment, RoutingRule, RuleProviderPlan
from ..profile_languages import load_profile_languages
from ..plans.ini_mvp import (
    IniMvpPlan,
    account_protection_group_candidates,
    load_ini_mvp_plan,
)
from .template import load_template, render_template


def service_region_groups(service: dict[str, object]) -> list[str]:
    return list(compiled_service_region_groups(legacy_service_spec(service)))


def all_region_groups() -> list[str]:
    return list(load_catalog().all_region_groups)


def manual_group_proxies(strict: bool) -> list[str]:
    return list(compile_mihomo_profile(strict=strict, include_process_rules=False).manual_group_proxies)


def service_auto_proxies(service: dict[str, object], strict: bool) -> list[str]:
    return list(compile_service_routing(legacy_service_spec(service), strict=strict).auto_proxies)


def service_ui_proxies(service: dict[str, object], strict: bool) -> list[str]:
    return list(compile_service_routing(legacy_service_spec(service), strict=strict).ui_proxies)


def yaml_proxy_list(groups: list[str] | tuple[str, ...], indent_level: int = 4) -> list[str]:
    prefix = " " * indent_level
    return [f"{prefix}- {yaml_string(group)}" for group in groups]


def _yaml_single_quoted(value: str) -> str:
    if any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in value):
        return yaml_string(value)
    return "'" + value.replace("'", "''") + "'"


def _group_block(name: str, group_type: str, lines: list[str]) -> str:
    return "\n".join([f"- name: {yaml_string(name)}", f"  type: {group_type}", *lines])


def _render_proxy_groups(
    plan: MihomoProfilePlan,
    catalog: Catalog | None = None,
    account_plan: IniMvpPlan | None = None,
) -> str:
    catalog = catalog or load_catalog()
    account_plan = account_plan or load_ini_mvp_plan()
    account_protection = account_plan["accountProtection"]
    protected_service = next(
        (
            service
            for service in plan.services
            if service.service.id == account_protection["serviceId"]
        ),
        None,
    )
    if protected_service is None:
        raise RuntimeError("Mihomo profile is missing its account-protected service")
    if protected_service.service.group != account_protection["protectedGroup"]:
        raise RuntimeError("Mihomo account-protected group does not match the INI MVP plan")
    protected_candidates = account_protection_group_candidates(account_plan)
    blocks = [
        _group_block(catalog.group("manual"), "select", ["  proxies:", *yaml_proxy_list(plan.manual_group_proxies), f"  filter: {yaml_string(catalog.ai_pool_filter)}", "  use:", "    - provider1"]),
        _group_block(catalog.group("auto"), "select", ["  proxies:", *yaml_proxy_list((catalog.group("reject"), *catalog.all_region_groups))]),
    ]
    for policy_group in plan.policy_groups:
        lines = [
            "  proxies:",
            *yaml_proxy_list(tuple(candidate.value for candidate in policy_group.candidates)),
        ]
        if policy_group.default_selected is not None:
            lines.append(f"  default-selected: {yaml_string(policy_group.default_selected)}")
        if policy_group.include_provider_nodes:
            lines.extend(["  use:", "    - provider1"])
        blocks.append(_group_block(policy_group.name, policy_group.kind, lines))
    for service in plan.services:
        proxies = (
            protected_candidates
            if service.service.id == account_protection["serviceId"]
            else service.ui_proxies
        )
        blocks.append(_group_block(service.service.group, "select", ["  proxies:", *yaml_proxy_list(proxies)]))
        if service.auto_group != catalog.group("auto"):
            blocks.append(_group_block(service.auto_group, "select", ["  proxies:", *yaml_proxy_list((catalog.group("reject"), *service.region_groups))]))
    blocks.append(_group_block(catalog.group("reject"), "select", ["  proxies:", "    - REJECT"]))
    blocks.append(_group_block(catalog.group("fallback"), "select", ["  proxies:", *yaml_proxy_list(plan.fallback_group_proxies)]))
    for region in plan.primary_regions:
        blocks.append(_group_block(region.group, "select", [f"  filter: {_yaml_single_quoted(region.filter_pattern)}", "  proxies:", "    - REJECT", "  use:", "    - provider1"]))
    blocks.append(_group_block(plan.other_region_group, "select", [f"  filter: {yaml_string(catalog.ai_pool_filter)}", f"  exclude-filter: {yaml_string(catalog.known_region_exclude_pattern)}", "  proxies:", "    - REJECT", "  use:", "    - provider1"]))
    blocks.append(_group_block(catalog.group("direct"), "select", ["  proxies:", "    - DIRECT"]))
    return "\n".join(blocks).rstrip()


def render_proxy_groups(
    strict: bool,
    *,
    catalog: Catalog | None = None,
    include_process_rules: bool | None = None,
    account_plan: IniMvpPlan | None = None,
) -> str:
    resolved_catalog = catalog or load_catalog()
    resolved_account_plan = account_plan or load_ini_mvp_plan()
    process_rules = (
        _settings.process_rules_enabled()
        if include_process_rules is None
        else include_process_rules
    )
    return _render_proxy_groups(
        compile_mihomo_profile(
            strict=strict,
            include_process_rules=process_rules,
            catalog=resolved_catalog,
        ),
        catalog=resolved_catalog,
        account_plan=resolved_account_plan,
    )


def _render_routing_rule(rule: RoutingRule) -> str:
    if rule.kind == "MATCH":
        fields = [rule.kind, rule.target or ""]
    else:
        fields = [rule.kind, rule.value]
        if rule.target is not None:
            fields.append(rule.target)
        fields.extend(rule.options)
    return f"  - {yaml_string(','.join(fields))}"


def _render_routing_entries(entries: tuple[RoutingComment | RoutingRule, ...]) -> str:
    return "\n".join(
        entry.text if isinstance(entry, RoutingComment) else _render_routing_rule(entry)
        for entry in entries
    )


def render_yaml_rules(strict: bool, include_process_rules: bool) -> str:
    return _render_routing_entries(
        compile_routing_entries(strict=strict, include_process_rules=include_process_rules)
    )


def _render_provider(provider: RuleProviderPlan) -> str:
    return "\n".join([f"{provider.name}:", f"  behavior: {provider.behavior}", f"  interval: {provider.interval}", "  type: http", f"  url: {yaml_string(provider.url)}", f"  format: {provider.format}"])


def _render_rule_provider_plans(providers: tuple[RuleProviderPlan, ...]) -> str:
    return "\n\n".join(_render_provider(provider) for provider in providers)


def render_rule_providers(include_process_rules: bool, strict: bool) -> str:
    return _render_rule_provider_plans(
        compile_rule_providers(strict=strict, include_process_rules=include_process_rules)
    )

def render_secret_lines(language: str | None = None) -> list[str]:
    secret = _settings.openclash_secret()
    if secret:
        return [f"secret: {yaml_string(secret)}"]
    if language is None:
        warning = "# WARNING: Set OPENCLASH_SECRET before deploying. Do not commit real secrets."
    else:
        _, comment_copy = load_profile_languages()
        warning = comment_copy[language]["yaml"]["comments"]["secretWarning"]
    return [
        warning,
        'secret: ""',
    ]

def _profile_policy_notes(strict: bool) -> str:
    if strict:
        return "\n".join(
            [
                "# 嚴格版 AI kill-switch：",
                "# 1. 指定 AI 規則走對應服務組",
                "# 2. 上游 AI guard GEOSITE 命中後直落 ⛔ 拒絕",
                "# 3. 最終 MATCH 仍然直落 ⛔ 拒絕",
            ]
        )
    return "# 寬鬆版最終 MATCH 會落到 🐟 漏網之魚，並以 ⛔ 拒絕作最後兜底。"


def render_yaml(
    strict: bool,
    language: str | None = None,
    *,
    catalog: Catalog | None = None,
    include_process_rules: bool | None = None,
    account_plan: IniMvpPlan | None = None,
) -> str:
    catalog = catalog or load_catalog()
    account_plan = account_plan or load_ini_mvp_plan()
    process_rules = (
        _settings.process_rules_enabled()
        if include_process_rules is None
        else include_process_rules
    )
    plan = compile_mihomo_profile(strict=strict, include_process_rules=process_rules, catalog=catalog)
    template = load_template(_settings.TEMPLATE_DIR / "Custom_Clash_AI.yaml.tpl")
    yaml_header = ""
    if language is None:
        title = zh_hk("YAML 配置文件（AI 专用严格版）" if strict else "YAML 配置文件（AI 专用）")
        policy_notes = _profile_policy_notes(strict)
        comments = {
            "profileMarker": "# Custom_OpenClash_Rules",
            "description": (
                "# 適用於需要 AI 分流與 DNS 洩漏保護的 OpenWrt / OpenClash 場景\n"
                "# 基於 Custom_Clash.yaml 精簡：僅保留 AI 分流與基礎網路配置"
            ),
            "generated": "# GENERATED by internal/python/generate_ai_profiles.py. Do not edit manually.",
            "sections": {
                "ports": "# ==================== 端口配置 Port Configuration ====================",
                "proxyProviders": "# ==================== 代理提供者 Proxy Provider ====================",
                "geodata": "# ==================== 地理数据库配置 GeoData Configuration ====================",
                "logging": "# ==================== 日志与控制 ====================",
                "profile": "# ==================== 配置文件存储 Profile ====================",
                "tun": "# ==================== TUN 虚拟网卡配置 ====================",
                "proxyGroups": "# ==================== 代理策略组 Proxy Groups ====================",
                "rules": "# ==================== 分流规则 Rules ====================",
                "ruleProviders": "# ==================== 规则提供者 Rule Providers ====================",
            },
        }
    else:
        _, comment_copy = load_profile_languages()
        localized = comment_copy.get(language)
        if localized is None:
            raise ValueError(f"Unsupported profile language: {language}")
        yaml_copy = localized["yaml"]
        policy_key = "strict" if strict else "balanced"
        title = yaml_copy["titles"][policy_key]
        policy_notes = "\n".join(yaml_copy["policyNotes"][policy_key])
        comments = yaml_copy["comments"]
        yaml_header = "\n".join(yaml_copy["header"]) + "\n"
    rendered = render_template(
        template,
        {
            "PROFILE_MARKER": comments["profileMarker"],
            "TITLE": title,
            "PROFILE_DESCRIPTION": "\n".join(comments["description"])
            if language is not None
            else comments["description"],
            "PROFILE_POLICY_NOTES": policy_notes,
            "GENERATOR_NOTE": comments["generated"],
            **{
                "PORTS_SECTION": comments["sections"]["ports"],
                "PROXY_PROVIDERS_SECTION": comments["sections"]["proxyProviders"],
                "GEODATA_SECTION": comments["sections"]["geodata"],
                "LOGGING_SECTION": comments["sections"]["logging"],
                "PROFILE_SECTION": comments["sections"]["profile"],
                "TUN_SECTION": comments["sections"]["tun"],
                "PROXY_GROUPS_SECTION": comments["sections"]["proxyGroups"],
                "RULES_SECTION": comments["sections"]["rules"],
                "RULE_PROVIDERS_SECTION": comments["sections"]["ruleProviders"],
            },
            "PROVIDER_NOISE_EXCLUDE_PATTERN": yaml_string(catalog.provider_noise_exclude_pattern),
            "SECRET_LINES": "\n".join(render_secret_lines(language)),
            "DNS_CONFIG": render_dns_config(catalog, plan.dns_policies),
            "PROXY_GROUPS": indent(_render_proxy_groups(plan, catalog, account_plan), 2),
            "RULES": indent(_render_routing_entries(plan.routing_entries), 2),
            "RULE_PROVIDERS": indent(_render_rule_provider_plans(plan.rule_providers), 2),
        },
    )
    return f"{yaml_header}{rendered}"
