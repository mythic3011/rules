#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Generate adblock outputs from upstream sources.

Outputs per category:
  - dns/<category>.dnsmasq.conf
  - dns/<category>.hosts.txt
  - rule/<lite rule-provider>.yaml

Source of truth:
  - internal/config/filtering/categories.yaml
  - internal/config/filtering/sources/*.yaml
  - internal/config/filtering/domain-policies.yaml
  - internal/config/filtering/seeds/*-lite.txt
  - dns/local_*list.txt
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
_PY_ROOT = Path(__file__).resolve().parent
if str(_PY_ROOT) not in sys.path:
    sys.path.insert(0, str(_PY_ROOT))

from ai_profiles.io_utils import (
    atomic_write_text,
    fetch_https_bytes,
    load_yaml_unique,
    make_unique_yaml_loader,
    safe_resolve_under,
)
DATA_DIR = ROOT / "internal" / "config"
FILTER_DATA_DIR = DATA_DIR / "filtering"
DNS_DIR = ROOT / "dns"
RULE_DIR = ROOT / "rule"
REPORTS_DIR = ROOT / "web" / "reports"

REPO_SLUG = "mythic3011/rules"
REPO_URL = f"https://github.com/{REPO_SLUG}"

CATEGORY_CONFIG = FILTER_DATA_DIR / "categories.yaml"
POLICY_CONFIG = FILTER_DATA_DIR / "domain-policies.yaml"

DOMAIN_RE = re.compile(
    r"^(?=.{1,253}$)(?!-)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$"
)

IP_RULE_HINT_RE = re.compile(r"(^|_)(ip|classical_ip)(\.|_|$)", re.IGNORECASE)
DNSMASQ_LINE_RE = re.compile(r"^(?:address|server)=/\.?([^/]+)/#?$")
_HOSTS_BLOCK_IPS = frozenset({"0.0.0.0", "127.0.0.1", "::", "::1"})
_ADBLOCK_COSMETIC_MARKERS = ("##", "#@#", "#?#", "#$#", "#%#")
_ADBLOCK_REJECT_MODIFIER_PREFIXES = (
    "~",
    "badfilter",
    "domain=",
    "denyallow=",
    "third-party",
    "3p",
    "first-party",
    "1p",
    "removeparam",
    "redirect",
    "rewrite",
)
_YAML_LOADER = make_unique_yaml_loader(ValueError)
MAX_SOURCE_BYTES = 32 * 1024 * 1024

_DOMAIN_INPUTS = ("domain",)
_DOMAIN_MODES = ("exact_domain", "domain_suffix")
_CIDR_INPUTS = ("ip",)
_CIDR_MODES = ("exact_ip", "cidr_containment")
_MIXED_INPUTS = ("domain", "ip")
_MIXED_MODES = (
    "exact_domain",
    "domain_suffix",
    "domain_keyword",
    "exact_ip",
    "cidr_containment",
)


def read_simple_list(path: Path) -> list[str]:
    if not path.exists():
        return []
    items: list[str] = []
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip().lower()
        if not line or line.startswith("#"):
            continue
        items.append(line)
    return items


def normalize_domain(raw: str) -> str | None:
    value = raw.strip().lower()
    if not value or value.startswith("#"):
        return None

    dnsmasq_prefix = False
    for prefix in ("address=/.", "address=/", "server=/.", "server=/"):
        if value.startswith(prefix):
            value = value[len(prefix) :].rstrip("/")
            dnsmasq_prefix = True
            break
    if not dnsmasq_prefix:
        for prefix in ("||", "|", "*.", "."):
            if value.startswith(prefix):
                value = value[len(prefix) :]
        if value.endswith("^"):
            value = value[:-1]

    if not value or any(ch in value for ch in " *!@[]()%:,\\/#$^?"):
        return None
    value = value.strip(".")
    if not value or not DOMAIN_RE.match(value):
        return None
    return value


def fetch_text(url: str) -> str:
    data, _, _ = fetch_https_bytes(
        url,
        timeout=60.0,
        max_bytes=MAX_SOURCE_BYTES,
        user_agent="mythic3011-rules-adblock-generator/1.0",
        accept="text/plain, */*",
    )
    return data.decode("utf-8", errors="replace")


def parse_domainswild2(text: str) -> set[str]:
    domains: set[str] = set()
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or line.startswith("!"):
            continue
        domain = normalize_domain(line)
        if domain:
            domains.add(domain)
    return domains


def parse_dnsmasq_conf(text: str) -> set[str]:
    domains: set[str] = set()
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        match = DNSMASQ_LINE_RE.match(line)
        if not match:
            continue
        domain = normalize_domain(match.group(1))
        if domain:
            domains.add(domain)
    return domains


def parse_hosts(text: str) -> set[str]:
    domains: set[str] = set()
    for raw_line in text.splitlines():
        line = raw_line.split("#", 1)[0].strip()
        if not line:
            continue
        parts = line.split()
        if len(parts) < 2 or parts[0] not in _HOSTS_BLOCK_IPS:
            continue
        for candidate in parts[1:]:
            domain = normalize_domain(candidate)
            if domain:
                domains.add(domain)
    return domains


PARSERS = {
    "domainswild2": parse_domainswild2,
    "dnsmasq_conf": parse_dnsmasq_conf,
    "hosts": parse_hosts,
}


def parse_simple_yaml_sources(text: str) -> list[dict[str, object]]:
    loaded = load_yaml_unique(text, loader_cls=_YAML_LOADER, error_cls=ValueError)
    if loaded is None:
        return []
    if not isinstance(loaded, dict):
        raise ValueError("sources config root must be a mapping")
    raw_sources = loaded.get("sources") or []
    if not isinstance(raw_sources, list):
        raise ValueError("sources must be a list")
    sources: list[dict[str, object]] = []
    for item in raw_sources:
        if not isinstance(item, dict):
            raise ValueError("source entry must be a mapping")
        sources.append(dict(item))
    return sources


def _adblock_modifiers_supported(modifiers: str) -> bool:
    for raw_opt in modifiers.split(","):
        opt = raw_opt.strip().lower()
        if not opt:
            continue
        for rejected in _ADBLOCK_REJECT_MODIFIER_PREFIXES:
            if opt == rejected or opt.startswith(rejected):
                return False
    return True


def parse_adblock_domains(text: str) -> set[str]:
    domains: set[str] = set()
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("!") or line.startswith("[") or line.startswith("#"):
            continue
        if line.startswith("@@"):
            continue
        if any(marker in line for marker in _ADBLOCK_COSMETIC_MARKERS):
            continue
        rule_body, sep, modifiers = line.partition("$")
        if sep and not _adblock_modifiers_supported(modifiers):
            continue
        if "/" in rule_body or "*" in rule_body or "?" in rule_body:
            continue
        domain = normalize_domain(rule_body)
        if domain:
            domains.add(domain)
    return domains


def parse_plain_domains(text: str) -> set[str]:
    domains: set[str] = set()
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        domain = normalize_domain(line)
        if domain:
            domains.add(domain)
    return domains


PARSERS["adblock_domains"] = parse_adblock_domains
PARSERS["plain_domains"] = parse_plain_domains


def load_sources(config_path: Path, custom_config_path: Path | None = None) -> list[dict]:
    sources: list[dict] = []
    config_text = config_path.read_text(encoding="utf-8")
    sources.extend(parse_simple_yaml_sources(config_text))
    if custom_config_path and custom_config_path.exists():
        sources.extend(parse_simple_yaml_sources(custom_config_path.read_text(encoding="utf-8")))
    sources = [item for item in sources if item.get("enabled", True)]
    return sorted(sources, key=lambda item: int(item.get("priority", 100)))


def load_policies() -> dict[str, object]:
    return parse_yaml_tree(POLICY_CONFIG.read_text(encoding="utf-8"))


def resolve_path(path_value: object) -> Path:
    return safe_resolve_under(ROOT, path_value)


def load_categories() -> dict[str, dict[str, object]]:
    raw = parse_yaml_tree(CATEGORY_CONFIG.read_text(encoding="utf-8"))
    categories = raw.get("categories", {})
    if not isinstance(categories, dict):
        return {}
    return categories


def parse_scalar(value: str) -> object:
    value = value.strip()
    if value == "[]":
        return []
    if value.startswith("[") and value.endswith("]"):
        inner = value[1:-1].strip()
        if not inner:
            return []
        return [part.strip().strip("'\"").lower() for part in inner.split(",") if part.strip()]
    if value.lower() == "true":
        return True
    if value.lower() == "false":
        return False
    return value


def parse_yaml_tree(text: str) -> dict[str, object]:
    loaded = load_yaml_unique(text, loader_cls=_YAML_LOADER, error_cls=ValueError)
    if loaded is None:
        return {}
    if not isinstance(loaded, dict):
        raise ValueError("YAML document root must be a mapping")
    return loaded


def to_list(value: object) -> list[str]:
    if isinstance(value, list):
        return [str(item).strip().lower() for item in value if isinstance(item, str) and item.strip()]
    return []


def _policy_bucket(global_rules: object, category_rules: object, kind: str) -> dict[str, object]:
    global_map = global_rules if isinstance(global_rules, dict) else {}
    category_map = category_rules if isinstance(category_rules, dict) else {}
    exact = set(to_list(global_map.get(f"{kind}_exact")) + to_list(category_map.get(f"{kind}_exact")))
    suffix = set(to_list(global_map.get(f"{kind}_suffix")) + to_list(category_map.get(f"{kind}_suffix")))
    keywords = set(to_list(global_map.get(f"{kind}_keyword")) + to_list(category_map.get(f"{kind}_keyword")))
    keyword_re = (
        re.compile("|".join(re.escape(k) for k in sorted(keywords)))
        if keywords
        else None
    )
    return {
        "exact": exact,
        "suffix": suffix,
        "keyword": keywords,
        "keyword_re": keyword_re,
    }


def _matches_policy_bucket(domain: str, bucket: dict[str, object]) -> bool:
    if domain in bucket["exact"]:  # type: ignore[operator]
        return True
    suffixes = bucket["suffix"]  # type: ignore[assignment]
    if suffixes:
        parts = domain.split(".")
        for idx in range(len(parts)):
            if ".".join(parts[idx:]) in suffixes:
                return True
    keyword_re = bucket.get("keyword_re")
    if keyword_re is not None:
        return keyword_re.search(domain) is not None  # type: ignore[union-attr]
    keywords = bucket["keyword"]  # type: ignore[assignment]
    return any(keyword in domain for keyword in keywords)


def should_exclude(domain: str, include: dict[str, object], exclude: dict[str, object]) -> bool:
    if _matches_policy_bucket(domain, include):
        return False
    return _matches_policy_bucket(domain, exclude)


def apply_policies(domains: set[str], category: str, policies: dict[str, object]) -> set[str]:
    global_rules = policies.get("global", {})
    categories = policies.get("categories", {})
    category_rules = categories.get(category, {}) if isinstance(categories, dict) else {}
    include = _policy_bucket(global_rules, category_rules, "include")
    exclude = _policy_bucket(global_rules, category_rules, "exclude")
    result = {domain for domain in domains if not should_exclude(domain, include, exclude)}
    result.update(include["exact"])  # type: ignore[arg-type]
    return result


def _fetch_and_parse_source(source: dict) -> tuple[dict, set[str]]:
    parser_name = str(source["format"])
    parser = PARSERS[parser_name]
    text = fetch_text(str(source["url"]))
    domains = parser(text)
    return source, domains


def collect_domains(
    config_path: Path, custom_config_path: Path | None = None
) -> tuple[set[str], list[dict[str, object]], dict[str, int]]:
    sources = load_sources(config_path, custom_config_path)
    if not sources:
        return set(), [], {}

    max_workers = min(16, len(sources))
    with ThreadPoolExecutor(max_workers=max_workers) as executor:
        results = list(executor.map(_fetch_and_parse_source, sources))

    all_domains: set[str] = set()
    source_entries: list[dict[str, object]] = []
    counts: dict[str, int] = {}

    for source, domains in results:
        counts[str(source["id"])] = len(domains)
        all_domains.update(domains)
        source_entries.append(
            {
                "id": str(source["id"]),
                "format": str(source["format"]),
                "priority": int(source.get("priority", 100)),
                "url": str(source["url"]),
                "homepage": str(source.get("homepage", "")),
                "count": len(domains),
            }
        )
    return all_domains, source_entries, counts


def prune_covered_subdomains(sorted_domains: list[str]) -> list[str]:
    """Drop domains already covered by a parent domain under dnsmasq address=/parent/."""
    domain_set = set(sorted_domains)
    pruned: list[str] = []
    for domain in sorted_domains:
        covered = False
        idx = domain.find(".")
        while idx != -1:
            if domain[idx + 1 :] in domain_set:
                covered = True
                break
            idx = domain.find(".", idx + 1)
        if not covered:
            pruned.append(domain)
    return pruned


def build_header_lines(
    summary: dict[str, object],
    format_label: str,
    *,
    total_count: int | None = None,
) -> list[str]:
    total = summary["final_domain_count"] if total_count is None else total_count
    lines = [
        "# Generated by internal/python/generate_adblock_outputs.py",
        f"# REPO: {REPO_URL}",
        f"# SOURCE: {REPO_URL}/blob/main/internal/python/generate_adblock_outputs.py",
        f"# CATEGORY: {summary['category']}",
        f"# GENERATED_AT: {summary['generated_at']}",
        f"# TOTAL: {total}",
        f"# FORMAT: {format_label}",
    ]
    for source in summary["sources"]:
        source_id = source["id"]
        source_count = source["count"]
        source_homepage = source["homepage"] or source["url"]
        lines.append(f"# UPSTREAM {source_id}: {source_count}")
        lines.append(f"# UPSTREAM {source_id} HOMEPAGE: {source_homepage}")
    return lines


def build_dnsmasq(domains: list[str], summary: dict[str, object]) -> str:
    pruned_domains = prune_covered_subdomains(domains)
    header = [
        *build_header_lines(summary, "dnsmasq conf", total_count=len(pruned_domains)),
    ]
    body = [f"address=/{domain}/" for domain in pruned_domains]
    return "\n".join(header + [""] + body)


def build_hosts(domains: list[str], summary: dict[str, object]) -> str:
    header = [
        *build_header_lines(summary, "hosts"),
        "",
    ]
    body = [f"0.0.0.0 {domain}" for domain in domains]
    return "\n".join(header + body)


def build_clash_lite(domains: list[str], name: str, summary: dict[str, object]) -> str:
    payload = [f"  - '+.{domain}'" for domain in domains]
    header = [
        *build_header_lines(summary, f"Clash Domain Rule Provider ({name})"),
        "",
        "payload:",
    ]
    return "\n".join(header + payload)


def write_text(path: Path, content: str) -> None:
    atomic_write_text(path, content.rstrip() + "\n", mode=0o644)


def write_json(path: Path, payload: object) -> None:
    atomic_write_text(path, json.dumps(payload, indent=2, sort_keys=False) + "\n", mode=0o644)


def _rule_asset(
    rel_path: str,
    *,
    asset_class: str,
    supported_inputs: tuple[str, ...] | list[str],
    matcher_modes: tuple[str, ...] | list[str],
    searchable: bool,
    generated: bool,
    rule_source: str,
    notes: str,
) -> dict[str, object]:
    return {
        "path": rel_path,
        "asset_class": asset_class,
        "supported_inputs": list(supported_inputs),
        "matcher_modes": list(matcher_modes),
        "searchable": searchable,
        "generated": generated,
        "rule_source": rule_source,
        "notes": notes,
    }


def _unclassified_asset(rel_path: str) -> dict[str, object]:
    return _rule_asset(
        rel_path,
        asset_class="unsupported",
        supported_inputs=[],
        matcher_modes=[],
        searchable=False,
        generated=False,
        rule_source="unknown",
        notes="Unclassified artifact; excluded from matcher routing.",
    )


def _classify_dns_asset(name: str, rel_path: str) -> dict[str, object] | None:
    if name.endswith(".hosts.txt"):
        return _rule_asset(
            rel_path,
            asset_class="domain",
            supported_inputs=_DOMAIN_INPUTS,
            matcher_modes=_DOMAIN_MODES,
            searchable=True,
            generated=True,
            rule_source="adblock_pipeline",
            notes="Hosts-format domain output; never route IP containment here.",
        )
    if name.endswith(".dnsmasq.conf"):
        return _rule_asset(
            rel_path,
            asset_class="domain",
            supported_inputs=_DOMAIN_INPUTS,
            matcher_modes=_DOMAIN_MODES,
            searchable=True,
            generated=True,
            rule_source="adblock_pipeline",
            notes="dnsmasq domain output; never route IP containment here.",
        )
    if name.startswith("local_") and name.endswith(("_allowlist.txt", "_blocklist.txt")):
        return _rule_asset(
            rel_path,
            asset_class="domain",
            supported_inputs=_DOMAIN_INPUTS,
            matcher_modes=_DOMAIN_MODES,
            searchable=True,
            generated=False,
            rule_source="local_override",
            notes="Local domain override list for the DNS pipeline.",
        )
    return None


def _classify_raw_rule_list(name: str, rel_path: str) -> dict[str, object]:
    asset_class = "unsupported"
    supported_inputs: list[str] = []
    matcher_modes: list[str] = []
    notes = "Raw source list; do not search directly until format-specific parsing is formalized."
    if name.endswith("_Domain.list"):
        asset_class = "domain"
        supported_inputs = list(_DOMAIN_INPUTS)
        matcher_modes = list(_DOMAIN_MODES)
        notes = "Raw domain list; domain queries only."
    elif IP_RULE_HINT_RE.search(name):
        asset_class = "cidr"
        supported_inputs = list(_CIDR_INPUTS)
        matcher_modes = list(_CIDR_MODES)
        notes = "Raw IP-oriented list; IP queries only."
    return _rule_asset(
        rel_path,
        asset_class=asset_class,
        supported_inputs=supported_inputs,
        matcher_modes=matcher_modes,
        searchable=asset_class != "unsupported",
        generated=False,
        rule_source="raw_rule_list",
        notes=notes,
    )


def _classify_rule_dir_asset(name: str, rel_path: str) -> dict[str, object] | None:
    if name.endswith(".mrs"):
        return _rule_asset(
            rel_path,
            asset_class="unsupported",
            supported_inputs=[],
            matcher_modes=[],
            searchable=False,
            generated=True,
            rule_source="binary_rule_provider",
            notes="Binary provider; requires dedicated decoder before search is allowed.",
        )
    if name.endswith("_Domain.yaml"):
        return _rule_asset(
            rel_path,
            asset_class="domain",
            supported_inputs=_DOMAIN_INPUTS,
            matcher_modes=_DOMAIN_MODES,
            searchable=True,
            generated=True,
            rule_source="domain_rule_provider",
            notes="Pure domain provider; domain queries only.",
        )
    if name.endswith("_Classical_IP.yaml") or name.endswith("_IP.yaml"):
        return _rule_asset(
            rel_path,
            asset_class="cidr",
            supported_inputs=_CIDR_INPUTS,
            matcher_modes=_CIDR_MODES,
            searchable=True,
            generated=True,
            rule_source="ip_rule_provider",
            notes="Pure IP/CIDR provider; aggressive IP matching allowed here.",
        )
    if name.endswith("_Classical.yaml"):
        return _rule_asset(
            rel_path,
            asset_class="mixed",
            supported_inputs=_MIXED_INPUTS,
            matcher_modes=_MIXED_MODES,
            searchable=True,
            generated=True,
            rule_source="classical_rule_provider",
            notes="Mixed classical provider; parse by record type before matching.",
        )
    if name.endswith("_Port.yaml"):
        return _rule_asset(
            rel_path,
            asset_class="unsupported",
            supported_inputs=[],
            matcher_modes=[],
            searchable=False,
            generated=True,
            rule_source="port_rule_provider",
            notes="Port-oriented rule provider; out of scope for IP/domain matcher v1.",
        )
    if name.endswith(".list"):
        return _classify_raw_rule_list(name, rel_path)
    return None


def classify_rule_asset(path: Path) -> dict[str, object]:
    relative_path = path.relative_to(ROOT)
    rel_path = str(relative_path)
    name = path.name
    top = relative_path.parts[0] if relative_path.parts else ""
    if top == "dns":
        classified = _classify_dns_asset(name, rel_path)
        if classified is not None:
            return classified
    elif top == "rule":
        classified = _classify_rule_dir_asset(name, rel_path)
        if classified is not None:
            return classified
    return _unclassified_asset(rel_path)


def build_rule_asset_inventory(generated_at: str) -> dict[str, object]:
    inventory_paths: list[Path] = []
    inventory_paths.extend(sorted(DNS_DIR.glob("*.txt")))
    inventory_paths.extend(sorted(DNS_DIR.glob("*.conf")))
    inventory_paths.extend(sorted(RULE_DIR.glob("*")))

    assets = [classify_rule_asset(path) for path in inventory_paths if path.is_file()]
    counts_by_class: dict[str, int] = {}
    for asset in assets:
        asset_class = str(asset["asset_class"])
        counts_by_class[asset_class] = counts_by_class.get(asset_class, 0) + 1

    return {
        "generated_at": generated_at,
        "repo": REPO_URL,
        "contract": f"{REPO_URL}/blob/main/docs/guides/openclash/RULE_ASSET_MATCHING_CONTRACT.md",
        "assets": assets,
        "counts_by_class": counts_by_class,
    }


def _generated_timestamp() -> str:
    raw_epoch = os.environ.get("SOURCE_DATE_EPOCH", "").strip()
    if raw_epoch:
        dt = datetime.fromtimestamp(int(raw_epoch), tz=timezone.utc)
    else:
        dt = datetime.now(timezone.utc)
    return dt.replace(microsecond=0).isoformat().replace("+00:00", "Z")


def main() -> int:
    policies = load_policies()
    categories = load_categories()
    generated_at = _generated_timestamp()
    index_payload: dict[str, object] = {
        "generated_at": generated_at,
        "repo": REPO_URL,
        "generator": f"{REPO_URL}/blob/main/internal/python/generate_adblock_outputs.py",
        "categories": [],
    }
    for category, raw_meta in categories.items():
        meta = {
            "source_config": resolve_path(raw_meta["source_config"]),
            "custom_source_config": resolve_path(raw_meta["custom_source_config"]),
            "lite_seed": resolve_path(raw_meta["lite_seed"]),
            "allowlist": resolve_path(raw_meta["allowlist"]),
            "blocklist": resolve_path(raw_meta["blocklist"]),
            "dnsmasq_output": resolve_path(raw_meta["dnsmasq_output"]),
            "hosts_output": resolve_path(raw_meta["hosts_output"]),
            "clash_output": resolve_path(raw_meta["clash_output"]),
            "clash_name": raw_meta["clash_name"],
        }
        try:
            upstream_domains, source_entries, source_counts = collect_domains(
                meta["source_config"], meta["custom_source_config"]
            )
        except Exception as exc:  # fail loudly so CI and cron can stop
            print(f"[error] Failed to collect upstream blocklists for {category}: {exc}", file=sys.stderr)
            return 1

        allowlist = set(read_simple_list(meta["allowlist"]))
        local_blocklist = set(read_simple_list(meta["blocklist"]))

        merged_domains = upstream_domains | local_blocklist
        post_allowlist_domains = merged_domains - allowlist
        final_domains = apply_policies(post_allowlist_domains, category, policies)
        sorted_domains = sorted(final_domains)

        clash_seed = set(read_simple_list(meta["lite_seed"]))
        clash_domains_set = (clash_seed | local_blocklist) - allowlist
        clash_domains_set = apply_policies(clash_domains_set, category, policies)
        clash_domains = sorted(clash_domains_set)

        dnsmasq_domains = prune_covered_subdomains(sorted_domains)
        summary = {
            "category": category,
            "generated_at": generated_at,
            "source_config": str(meta["source_config"].relative_to(ROOT)),
            "custom_source_config": str(meta["custom_source_config"].relative_to(ROOT)),
            "allowlist": str(meta["allowlist"].relative_to(ROOT)),
            "blocklist": str(meta["blocklist"].relative_to(ROOT)),
            "dnsmasq_output": str(meta["dnsmasq_output"].relative_to(ROOT)),
            "hosts_output": str(meta["hosts_output"].relative_to(ROOT)),
            "clash_output": str(meta["clash_output"].relative_to(ROOT)),
            "clash_name": str(meta["clash_name"]),
            "upstream_unique_count": len(upstream_domains),
            "local_blocklist_count": len(local_blocklist),
            "allowlist_count": len(allowlist),
            "merged_pre_allowlist_count": len(merged_domains),
            "post_allowlist_count": len(post_allowlist_domains),
            "final_domain_count": len(sorted_domains),
            "dnsmasq_domain_count": len(dnsmasq_domains),
            "clash_seed_count": len(clash_seed),
            "clash_domain_count": len(clash_domains),
            "sources": source_entries,
        }

        write_text(meta["dnsmasq_output"], build_dnsmasq(sorted_domains, summary))
        write_text(meta["hosts_output"], build_hosts(sorted_domains, summary))
        write_text(meta["clash_output"], build_clash_lite(clash_domains, meta["clash_name"], summary))
        write_json(REPORTS_DIR / f"{category}.summary.json", summary)

        index_payload["categories"].append(
            {
                "category": category,
                "final_domain_count": len(sorted_domains),
                "dnsmasq_domain_count": len(dnsmasq_domains),
                "clash_domain_count": len(clash_domains),
                "source_count": len(source_entries),
                "report": f"reports/{category}.summary.json",
                "dnsmasq_output": str(meta["dnsmasq_output"].relative_to(ROOT)),
                "hosts_output": str(meta["hosts_output"].relative_to(ROOT)),
                "clash_output": str(meta["clash_output"].relative_to(ROOT)),
            }
        )

        print(
            f"Generated {meta['dnsmasq_output'].relative_to(ROOT)} with {len(dnsmasq_domains)} domains."
        )
        print(f"Generated {meta['hosts_output'].relative_to(ROOT)} with {len(sorted_domains)} domains.")
        print(f"Generated {meta['clash_output'].relative_to(ROOT)} with {len(clash_domains)} domains.")
        print(f"Generated web/reports/{category}.summary.json with {len(source_entries)} sources.")
    write_json(REPORTS_DIR / "rule-assets.json", build_rule_asset_inventory(generated_at))
    write_json(REPORTS_DIR / "index.json", index_payload)
    print("Generated web/reports/rule-assets.json.")
    print("Generated web/reports/index.json.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
