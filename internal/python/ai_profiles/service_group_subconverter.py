from __future__ import annotations

from dataclasses import replace
from typing import Mapping

from .models import (
    Catalog,
    IniCandidate,
    IniClustersSection,
    IniGroupsSection,
    IniProxyGroup,
    IniRule,
    IniRulesSection,
    IniSelectGroup,
    IniSelectorsSection,
    IniServiceSelector,
    SubconverterPlan,
)
from .service_group_models import (
    SPECIAL_SERVICE_ROUTE_TOKENS,
    ResolvedServiceGroupSpec,
    ServiceGroupError,
    _negative_filter,
    _route_group_names,
)


def _service_rule_reference(rule: IniRule) -> tuple[str, str] | None:
    value = rule.url if rule.url is not None else rule.value
    if value is None:
        return None
    return rule.kind, value


def _route_candidate_map(catalog: Catalog) -> dict[str, str]:
    route_groups = {region.id: region.group for region in catalog.regions}
    route_groups.update(_route_group_names(catalog))
    return route_groups


def _route_candidate(
    token: str,
    catalog: Catalog,
    *,
    default_route_group: str | None,
    route_groups: Mapping[str, str] | None = None,
) -> IniCandidate:
    if token == "default":
        if default_route_group is None:
            raise ServiceGroupError("The default route has no canonical source group")
        return IniCandidate("group-ref", default_route_group)
    lookup = route_groups if route_groups is not None else _route_candidate_map(catalog)
    group_name = lookup.get(token)
    if group_name is None:
        raise ServiceGroupError(f"Unknown service group route: {token}")
    return IniCandidate("group-ref", group_name)


def _custom_selector_candidates(
    group: ResolvedServiceGroupSpec,
    catalog: Catalog,
    *,
    fail_closed: bool,
    disabled_service_ids: set[str],
    route_groups: Mapping[str, str] | None = None,
) -> tuple[IniCandidate, ...]:
    reject = IniCandidate("group-ref", catalog.group("reject"))
    if group.service_ids and set(group.service_ids) <= disabled_service_ids:
        return (reject,)
    routes = group.routes or ("reject",)
    if fail_closed:
        routes = ("reject", *(route for route in routes if route != "reject"))
    lookup = route_groups if route_groups is not None else _route_candidate_map(catalog)
    candidates = tuple(
        _route_candidate(
            route,
            catalog,
            default_route_group=group.default_route_group,
            route_groups=lookup,
        )
        for route in routes
    )
    if not candidates:
        return (reject,)
    return candidates


def apply_service_groups_to_subconverter_plan(
    plan: SubconverterPlan,
    groups: tuple[ResolvedServiceGroupSpec, ...],
    catalog: Catalog,
    *,
    disabled_service_ids: tuple[str, ...],
    fail_closed: bool,
    blocked_terms: tuple[str, ...],
    rule_owners: Mapping[tuple[str, str], set[str]],
    protected_service_id: str,
) -> SubconverterPlan:
    """Rebuild selectors, early-deny unassigned services, and rewrite exact refs."""
    reject = catalog.group("reject")
    service_group_names = {
        service.group
        for service in catalog.services
        if "subconverter" in service.projections
    }
    assigned: dict[str, ResolvedServiceGroupSpec] = {
        service_id: group
        for group in groups
        for service_id in group.service_ids
    }
    unassigned_refs = {
        rule_ref
        for rule_ref, owners in rule_owners.items()
        if any(service_id not in assigned for service_id in owners)
    }
    protected_group_spec = next(
        (group for group in groups if protected_service_id in group.service_ids),
        None,
    )
    if protected_group_spec is None:
        raise ServiceGroupError("The protected service group cannot be deleted or unassigned")
    disabled_service_id_set = set(disabled_service_ids)
    by_ref_target: dict[tuple[str, str], str] = {}
    for rule_ref, owners in rule_owners.items():
        destinations = {
            (
                reject
                if service_id not in assigned or service_id in disabled_service_id_set
                else assigned[service_id].name
            )
            for service_id in owners
        }
        if len(destinations) > 1:
            owner_list = ", ".join(sorted(owners))
            raise ServiceGroupError(
                "A shared service rule cannot be assigned to multiple service groups: "
                + owner_list
            )
        if destinations:
            by_ref_target[rule_ref] = next(iter(destinations))

    def rewrite_rule(rule: IniRule, *, service_cluster: bool) -> IniRule:
        ref = _service_rule_reference(rule)
        if ref is None or ref not in by_ref_target:
            return rule
        if not service_cluster and rule.target not in service_group_names:
            return rule
        return replace(rule, target=by_ref_target[ref])

    early_deny_rules: dict[tuple[str, str], IniRule] = {}

    def is_unassigned_rule(rule: IniRule) -> bool:
        ref = _service_rule_reference(rule)
        if ref is None or ref not in unassigned_refs:
            return False
        # Keep one deny per exact service reference, matching the Worker map.
        # Assignment later in the scan replaces the rule but preserves its
        # original insertion order.
        early_deny_rules[ref] = replace(rule, target=reject)
        return True

    existing_group_names = {
        group.name
        for section in plan.sections
        if isinstance(section, IniGroupsSection)
        for group in section.groups
    } | {
        selector.group.name
        for section in plan.sections
        if isinstance(section, IniSelectorsSection)
        for selector in section.selectors
    }
    region_tokens = {
        route
        for group in groups
        for route in group.routes
        if route not in SPECIAL_SERVICE_ROUTE_TOKENS
    }
    new_region_groups = [
        IniProxyGroup(
            name=region.group,
            kind="select",
            candidates=(IniCandidate("group-ref", reject),),
            filter_pattern=_negative_filter(region.filter_pattern, blocked_terms),
        )
        for region in catalog.regions
        if region.id in region_tokens and region.group not in existing_group_names
    ]
    new_group_names = {group.name for group in new_region_groups}
    route_groups = _route_candidate_map(catalog)

    sections = []
    for section in plan.sections:
        if isinstance(section, (IniRulesSection, IniClustersSection)):
            if isinstance(section, IniRulesSection):
                rules = tuple(
                    rewrite_rule(rule, service_cluster=False)
                    for rule in section.rules
                    if not is_unassigned_rule(rule)
                )
                sections.append(replace(section, rules=rules))
            else:
                clusters = tuple(
                    replace(
                        cluster,
                        rules=tuple(
                            rewrite_rule(rule, service_cluster=cluster.source == "service")
                            for rule in cluster.rules
                            if not is_unassigned_rule(rule)
                        ),
                    )
                    for cluster in section.clusters
                )
                if section.role == "service-rule-clusters" and unassigned_refs:
                    clusters = tuple(cluster for cluster in clusters if cluster.rules)
                sections.append(replace(section, clusters=clusters))
            continue

        if not isinstance(section, IniGroupsSection):
            sections.append(section)
            continue

        if section.role == "automatic-region-groups":
            groups_in_section = list(section.groups)
            other_index = next(
                (index for index, group in enumerate(groups_in_section) if group.name == catalog.group("other")),
                len(groups_in_section),
            )
            groups_in_section[other_index:other_index] = new_region_groups
            sections.append(replace(section, groups=tuple(groups_in_section)))
            continue

        if section.role == "stable-session-groups":
            sections.append(
                replace(
                    section,
                    groups=tuple(group for group in section.groups if group.name not in service_group_names),
                )
            )
            continue

        if section.role == "account-group":
            updated_groups = tuple(
                replace(
                    group,
                    candidates=_custom_selector_candidates(
                        protected_group_spec,
                        catalog,
                        fail_closed=True,
                        disabled_service_ids=disabled_service_id_set,
                        route_groups=route_groups,
                    ),
                )
                if group.name == protected_group_spec.name
                else group
                for group in section.groups
            )
            sections.append(replace(section, groups=updated_groups))
            continue

        sections.append(section)

    if early_deny_rules:
        before_index = next(
            (
                index
                for index, section in enumerate(sections)
                if isinstance(section, IniRulesSection) and section.role == "legacy-before"
            ),
            None,
        )
        if before_index is None:
            raise ServiceGroupError("Service deny rules have no safe insertion point")
        before = sections[before_index]
        sections[before_index] = replace(
            before,
            rules=(*early_deny_rules.values(), *before.rules),
        )

    selectors = tuple(
        IniServiceSelector(
            comments=(),
            group=IniSelectGroup(
                name=group.name,
                candidates=_custom_selector_candidates(
                    group,
                    catalog,
                    fail_closed=fail_closed,
                    disabled_service_ids=disabled_service_id_set,
                    route_groups=route_groups,
                ),
            ),
        )
        for group in groups
        if protected_service_id not in group.service_ids
    )
    sections = [
        replace(section, selectors=selectors)
        if isinstance(section, IniSelectorsSection) and section.role == "service-selectors"
        else section
        for section in sections
    ]
    if not any(isinstance(section, IniSelectorsSection) and section.role == "service-selectors" for section in sections):
        raise ServiceGroupError("INI plan is missing its service-selectors section")

    # Explicit names guard against a malformed input colliding with newly added
    # region groups; all other non-service names are rejected by the resolver.
    if {selector.group.name for selector in selectors} & new_group_names:
        raise ServiceGroupError("A service selector collides with a scoped region route group")
    return SubconverterPlan(tuple(sections))
