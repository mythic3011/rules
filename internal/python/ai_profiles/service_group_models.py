from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass
from typing import Iterable, Mapping

from .models import (
    Catalog,
    service_auto_group_name,
)

SERVICE_GROUP_ID_PATTERN = re.compile(r"^[a-z0-9][a-z0-9-]{0,62}$")
SERVICE_GROUP_MAX_GROUPS = 32
SERVICE_GROUP_MAX_NAME_LENGTH = 80
SERVICE_GROUP_MAX_ID_LENGTH = 63
SPECIAL_SERVICE_ROUTE_TOKENS = ("reject", "direct", "default", "other", "manual")


@dataclass(frozen=True, slots=True)
class ServiceGroupSpec:
    """A user-edited selector group in one output format's profile spec."""

    id: str
    name: str
    service_ids: tuple[str, ...]
    routes: tuple[str, ...]


@dataclass(frozen=True, slots=True)
class ResolvedServiceGroupSpec:
    id: str
    name: str
    service_ids: tuple[str, ...]
    routes: tuple[str, ...]
    default_route_group: str | None


class ServiceGroupError(ValueError):
    pass


def _unique(values: Iterable[str]) -> tuple[str, ...]:
    return tuple(dict.fromkeys(values))


def _utf16_length(value: str) -> int:
    try:
        return len(value.encode("utf-16-le")) // 2
    except UnicodeEncodeError:
        return SERVICE_GROUP_MAX_NAME_LENGTH + 1


def _group_name_is_safe(value: str) -> bool:
    if not value or value != value.strip() or _utf16_length(value) > SERVICE_GROUP_MAX_NAME_LENGTH:
        return False
    if any(char in value for char in (",", "`", "[", "]", "\\")):
        return False
    return not any(unicodedata.category(char) in {"Cc", "Zl", "Zp"} for char in value)


def _service_group_names(catalog: Catalog) -> set[str]:
    return {
        service.group
        for service in catalog.services
        if "subconverter" in service.projections or "mihomo" in service.projections
    }


def reserved_service_group_names(catalog: Catalog) -> tuple[str, ...]:
    """Return names occupied by non-service groups across generated formats."""
    service_names = _service_group_names(catalog)
    reserved = {name for name in catalog.groups.values() if name not in service_names}
    reserved.update(region.group for region in catalog.regions)
    reserved.update(
        service_auto_group_name(service.group)
        for service in catalog.services
        if "mihomo" in service.projections
    )
    reserved.update(group.name for group in catalog.profile_policy_groups)
    reserved.update(group.name for group in catalog.subconverter_foundation_groups)
    reserved.add(catalog.subconverter_final_group.name)
    reserved.update({"DIRECT", "REJECT"})
    return tuple(sorted(reserved))


def _route_group_names(catalog: Catalog) -> dict[str, str]:
    return {
        "reject": catalog.group("reject"),
        "direct": catalog.group("direct"),
        "default": catalog.group("auto"),
        "other": catalog.group("other"),
        "manual": catalog.group("manual"),
    }


def _route_token_map(catalog: Catalog) -> dict[str, str]:
    mapping: dict[str, str] = {
        "REJECT": "reject",
        "DIRECT": "direct",
    }
    for token, group_name in _route_group_names(catalog).items():
        mapping.setdefault(group_name, token)
    for region in catalog.regions:
        mapping.setdefault(region.group, region.id)
    region_ids = {region.id for region in catalog.regions}
    for key in catalog.stable_group_keys():
        region_id = key.removesuffix("-stable")
        if region_id in region_ids:
            mapping.setdefault(catalog.group(key), region_id)
    for service in catalog.services:
        if "mihomo" in service.projections:
            mapping.setdefault(service_auto_group_name(service.group), "default")
    return mapping


def _route_token_for_group_name(value: str, catalog: Catalog) -> str | None:
    return _route_token_map(catalog).get(value)


def _candidate_tokens(
    candidates,
    catalog: Catalog,
    *,
    route_token_by_group: Mapping[str, str] | None = None,
) -> tuple[str, ...]:
    token_map = route_token_by_group if route_token_by_group is not None else _route_token_map(catalog)
    tokens: list[str] = []
    for candidate in candidates:
        if candidate.kind != "group-ref":
            raise ServiceGroupError("Service group selectors may contain group references only")
        token = token_map.get(candidate.value)
        if token is None:
            raise ServiceGroupError(
                f"Service group selector references an unsupported route: {candidate.value}"
            )
        tokens.append(token)
    return _unique(tokens)


def _service_group_members(catalog: Catalog, output_format: str) -> dict[str, tuple[str, ...]]:
    projection = {"ini": "subconverter", "yaml": "mihomo"}.get(output_format)
    if projection is None:
        raise ServiceGroupError(f"Unsupported service group output format: {output_format}")
    members: dict[str, list[str]] = {}
    for service in catalog.services:
        if projection in service.projections:
            members.setdefault(service.group, []).append(service.id)
    return {name: tuple(ids) for name, ids in members.items()}


def _ordinary_allowed_routes(default_routes: tuple[str, ...], catalog: Catalog) -> tuple[str, ...]:
    return _unique((*default_routes, *(region.id for region in catalog.regions), "reject"))


def combine_filter(existing: str | None, terms: tuple[str, ...], *, positive: bool) -> str | None:
    if not terms:
        return existing
    joined = "|".join(f"(?:{term})" for term in terms)
    lookahead = f"(?=.*(?:{joined}))" if positive else f"(?!.*(?:{joined}))"
    if existing is None:
        return rf"(?i)^{lookahead}.*$"

    body = existing[4:] if existing.startswith("(?i)") else existing
    if body.startswith("^") and body.endswith("$"):
        inner = body[1:-1]
        return rf"(?i)^{lookahead}(?:{inner})$"
    # Unanchored filters match a substring anywhere in a node name; keep that
    # partial-match semantics with a positive lookahead so excluding/including
    # other regions still matches names like "🇰🇷 KR-01 Seoul".
    return rf"(?i)^{lookahead}(?=.*(?:{body})).*$"


def _negative_filter(existing: str, blocked_terms: tuple[str, ...]) -> str:
    combined = combine_filter(existing, blocked_terms, positive=False)
    return existing if combined is None else combined
