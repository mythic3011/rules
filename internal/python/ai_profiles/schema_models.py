from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Literal, Mapping


@dataclass(frozen=True, slots=True)
class DnsPolicyDecl:
    order: int
    selector: str
    resolver_set: str


@dataclass(frozen=True, slots=True)
class AdGuardHomeDecl:
    output_file: str
    upstream_snapshot_file: str | None = None
    upstream_base_url: str | None = None
    upstream_lists: tuple[str, ...] = ()


@dataclass(frozen=True, slots=True)
class GeositeRuleDecl:
    kind: Literal["geosite"]
    value: str


@dataclass(frozen=True, slots=True)
class RemoteRuleDecl:
    kind: Literal["remote"]
    provider_key: str
    url: str | None
    source: str | None
    path: str | None
    behavior: Literal["classical", "domain"]
    format: str
    interval: int
    ini_interval: int


UpstreamRuleDecl = GeositeRuleDecl | RemoteRuleDecl


@dataclass(frozen=True, slots=True)
class ProfileRouteDecl:
    kind: Literal["GEOSITE", "GEOIP"]
    value: str
    target_group_key: str
    options: tuple[str, ...]
    subconverter: bool


@dataclass(frozen=True, slots=True)
class SubconverterCandidateDecl:
    kind: Literal["group-ref", "node-filter"]
    value: str


@dataclass(frozen=True, slots=True)
class SubconverterGroupDecl:
    group_key: str
    candidates: tuple[SubconverterCandidateDecl, ...]


@dataclass(frozen=True, slots=True)
class SubconverterGroupsDecl:
    foundation: tuple[SubconverterGroupDecl, ...]
    final: SubconverterGroupDecl


@dataclass(frozen=True, slots=True)
class PolicyGroupCandidateDecl:
    kind: Literal["builtin", "group-ref"]
    value: str


@dataclass(frozen=True, slots=True)
class ProfilePolicyGroupDecl:
    id: str
    group_key: str
    kind: Literal["select"]
    candidates: tuple[PolicyGroupCandidateDecl, ...]
    default_selected: PolicyGroupCandidateDecl | None
    include_provider_nodes: bool
    mihomo_when: Literal["relaxed", "always"]
    subconverter: bool


@dataclass(frozen=True, slots=True)
class ProfileDocument:
    core_groups: Mapping[str, str]
    other_region_group: str
    provider_noise_exclude_terms: str
    ai_hk_exclude_terms: str
    ai_guard_geosites: tuple[str, ...]
    adguard_home: AdGuardHomeDecl | None
    dns_resolver_sets: Mapping[str, tuple[str, ...]]
    dns_policies: tuple[DnsPolicyDecl, ...]
    foundation_routes: tuple[ProfileRouteDecl, ...]
    subconverter_groups: SubconverterGroupsDecl
    policy_groups: tuple[ProfilePolicyGroupDecl, ...]


@dataclass(frozen=True, slots=True)
class RegionDecl:
    id: str
    group: str
    terms: str
    name: str = ""
    country_codes: tuple[str, ...] = ()
    aliases: tuple[str, ...] = ()
    keywords: tuple[str, ...] = ()


@dataclass(frozen=True, slots=True)
class ServiceAvailabilityDecl:
    working_regions: tuple[str, ...] = ()
    blocked_regions: tuple[str, ...] = ()


@dataclass(frozen=True, slots=True)
class RegionsDocument:
    primary_order: tuple[str, ...]
    regions: tuple[RegionDecl, ...]


@dataclass(frozen=True, slots=True)
class SubconverterSelectorDecl:
    mode: Literal["standard", "fixed", "stables"] = "standard"
    emit_when_legacy_replaced: bool = False
    group_keys: tuple[str, ...] = ()
    comments: tuple[str, ...] = ()


@dataclass(frozen=True, slots=True)
class SubconverterServiceDecl:
    selector: SubconverterSelectorDecl
    rule_cluster: str | None


@dataclass(frozen=True, slots=True)
class ServicePolicyDecl:
    group: str
    regions: tuple[str, ...]
    direct_relaxed: bool
    subconverter: SubconverterServiceDecl


@dataclass(frozen=True, slots=True)
class ServiceDecl:
    id: str
    provider_key: str
    group: str
    file: str
    upstream_rules: tuple[UpstreamRuleDecl, ...]
    payload: tuple[str, ...]
    regions: tuple[str, ...]
    direct_relaxed: bool
    availability: ServiceAvailabilityDecl
    dns_policies: tuple[DnsPolicyDecl, ...]
    subconverter: SubconverterServiceDecl
    projections: frozenset[Literal["mihomo", "subconverter"]]
    family: str | None = None
    policy_id: str | None = None


@dataclass(frozen=True, slots=True)
class ServicesDocument:
    services: tuple[ServiceDecl, ...]
    policies: Mapping[str, ServicePolicyDecl]


@dataclass(frozen=True, slots=True)
class CompanionRuleDecl:
    id: str
    category: Literal["ssh", "gaming", "finance", "privacy", "other"]
    provider_key: str
    group_key: str
    file: str
    render_mode: Literal["classical", "comment"]
    payload: tuple[str, ...]
    comments: tuple[str, ...]
    comment_lines: tuple[str, ...]
    mihomo: bool
    subconverter_cluster: str | None


@dataclass(frozen=True, slots=True)
class ProcessRuleDecl:
    key: str
    provider_key: str
    file: str
    group_key: str


@dataclass(frozen=True, slots=True)
class CompanionRulesDocument:
    rulesets: tuple[CompanionRuleDecl, ...]
    process_warning_lines: tuple[str, ...]
    process_rulesets: tuple[ProcessRuleDecl, ...]


@dataclass(frozen=True, slots=True)
class ExternalProviderDecl:
    behavior: Literal["domain", "classical"]
    file: str


@dataclass(frozen=True, slots=True)
class ExternalRouteDecl:
    id: str
    kind: Literal["RULE-SET", "GEOIP", "SRC-IP-CIDR", "MATCH"]
    value: str
    target_group_key: str
    strict_target_group_key: str | None
    options: tuple[str, ...]
    mihomo_when: Literal["relaxed", "always"]
    provider: ExternalProviderDecl | None
    subconverter_cluster: str | None


@dataclass(frozen=True, slots=True)
class ExternalRoutingDocument:
    routes: tuple[ExternalRouteDecl, ...]


@dataclass(frozen=True, slots=True)
class CatalogDocuments:
    catalog_dir: Path
    profile: ProfileDocument
    regions: RegionsDocument
    services: ServicesDocument
    companion_rules: CompanionRulesDocument
    external_routing: ExternalRoutingDocument
