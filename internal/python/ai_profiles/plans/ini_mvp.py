from __future__ import annotations

import copy
import json
from pathlib import Path
from typing import TypedDict, cast
from urllib.parse import urlparse

from ..settings import INI_MVP_PLAN_PATH
class IniMvpRemoteRule(TypedDict):
    kind: str
    target: str
    url: str
    interval: int

class IniMvpGeositeRule(TypedDict):
    kind: str
    target: str
    value: str

IniMvpRuleRecord = TypedDict(
    "IniMvpRuleRecord",
    {"kind": str, "target": str, "url": str, "interval": int, "value": str},
)

class IniMvpAccountProtection(TypedDict):
    serviceId: str
    protectedGroup: str
    rejectGroup: str

class IniMvpPlan(TypedDict):
    """Declared shape of internal/generated/ai-routing/hk.ini-mvp-plan.json (validated at load)."""

    schemaVersion: int
    policyVersion: str
    profile: str
    externalGroups: list[str]
    migration: dict[str, list[str]]
    accountProtection: IniMvpAccountProtection
    rules: dict[str, list[dict[str, object]]]
    groups: list[dict[str, object]]


def account_protection_group_candidates(plan: IniMvpPlan) -> tuple[str, ...]:
    """Return the canonical reject-first route choices for the protected service."""
    protected_name = plan["accountProtection"]["protectedGroup"]
    group = next((item for item in plan["groups"] if item.get("name") == protected_name), None)
    if group is None:
        raise RuntimeError("INI MVP account-protected group is missing")
    candidates = cast(list[dict[str, object]], group["candidates"])
    return tuple(cast(str, candidate["value"]) for candidate in candidates)

_INI_MVP_CACHE: dict[Path, tuple[int, int, IniMvpPlan]] = {}


def clear_ini_mvp_plan_cache() -> None:
    _INI_MVP_CACHE.clear()


def load_ini_mvp_plan(path: Path | None = None) -> IniMvpPlan:
    """Load the TypeScript-owned plan; Python only renders its declared shape."""
    plan_path = (path if path is not None else INI_MVP_PLAN_PATH).resolve()
    try:
        stat = plan_path.stat()
    except OSError as exc:
        raise RuntimeError(f"INI MVP plan is unavailable: {INI_MVP_PLAN_PATH}") from exc
    cached = _INI_MVP_CACHE.get(plan_path)
    if cached is not None and cached[0] == stat.st_mtime_ns and cached[1] == stat.st_size:
        return copy.deepcopy(cached[2])
    try:
        value = json.loads(plan_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise RuntimeError(f"INI MVP plan is unavailable: {INI_MVP_PLAN_PATH}") from exc
    if not isinstance(value, dict) or set(value) != {"schemaVersion", "policyVersion", "profile", "externalGroups", "migration", "accountProtection", "rules", "groups"}:
        raise RuntimeError("INI MVP plan has an unknown or incomplete shape")
    if type(value.get("schemaVersion")) is not int or value.get("schemaVersion") != 1 or value.get("profile") != "hk" or not isinstance(value.get("policyVersion"), str) or not value["policyVersion"]:
        raise RuntimeError("INI MVP plan has an unsupported version or profile")
    external_groups = value["externalGroups"]
    if not isinstance(external_groups, list) or not external_groups or any(not isinstance(group, str) or not group for group in external_groups) or len(set(external_groups)) != len(external_groups):
        raise RuntimeError("INI MVP plan has invalid external groups")
    migration = value["migration"]
    if not isinstance(migration, dict) or set(migration) != {"migratedServiceIds", "legacyReplacementIds"}:
        raise RuntimeError("INI MVP plan has an invalid migration shape")
    migrated_ids = migration.get("migratedServiceIds")
    replacement_ids = migration.get("legacyReplacementIds")
    if not isinstance(migrated_ids, list) or not migrated_ids or any(not isinstance(item, str) or not item for item in migrated_ids) or len(set(migrated_ids)) != len(migrated_ids):
        raise RuntimeError("INI MVP plan has invalid migrated service IDs")
    if not isinstance(replacement_ids, list) or not replacement_ids or any(not isinstance(item, str) or not item for item in replacement_ids) or len(set(replacement_ids)) != len(replacement_ids) or not set(replacement_ids).issubset(migrated_ids):
        raise RuntimeError("INI MVP plan has invalid legacy replacement IDs")
    account = value["accountProtection"]
    if not isinstance(account, dict) or set(account) != {"serviceId", "protectedGroup", "rejectGroup"} or any(not isinstance(account.get(key), str) or not account[key] for key in ("serviceId", "protectedGroup", "rejectGroup")):
        raise RuntimeError("INI MVP plan has invalid account protection metadata")
    if account["serviceId"] not in migrated_ids:
        raise RuntimeError("INI MVP protected service must be among migrated services")
    if account["rejectGroup"] not in external_groups:
        raise RuntimeError("INI MVP external groups must include the account reject group")
    rules = value["rules"]
    if not isinstance(rules, dict) or set(rules) != {"beforeLegacy", "afterLegacy"}:
        raise RuntimeError("INI MVP plan has an invalid rules shape")
    before_legacy = validate_ini_mvp_rules(rules.get("beforeLegacy"), "beforeLegacy")
    after_legacy = validate_ini_mvp_rules(rules.get("afterLegacy"), "afterLegacy")
    if len(before_legacy) < 2 or not after_legacy:
        raise RuntimeError("INI MVP plan requires ordered before/after legacy rules")
    all_rule_keys = [
        (record["kind"], record["target"], record.get("url"), record.get("interval"), record.get("value"))
        for record in [*before_legacy, *after_legacy]
    ]
    if len(set(all_rule_keys)) != len(all_rule_keys):
        raise RuntimeError("INI MVP plan rule records must be unique across sections")
    remote_urls = [
        record["url"]
        for record in [*before_legacy, *after_legacy]
        if record["kind"] == "remote-classical"
    ]
    if len(set(remote_urls)) != len(remote_urls):
        raise RuntimeError("INI MVP remote-classical provider URLs must be unique across targets")
    protected_rule_indexes = [
        index
        for index, record in enumerate(before_legacy)
        if record["kind"] == "remote-classical" and record["target"] == account["protectedGroup"]
    ]
    if len(protected_rule_indexes) != 1:
        raise RuntimeError("INI MVP beforeLegacy must contain exactly one remote-classical targeting the protected group")
    protected_index = protected_rule_indexes[0]
    if protected_index != len(before_legacy) - 1:
        raise RuntimeError("INI MVP protected remote-classical must appear last in beforeLegacy after ownership-override rules")
    for index, record in enumerate(before_legacy[:-1]):
        if record["kind"] != "remote-classical":
            raise RuntimeError("INI MVP ownership-override rules must be remote-classical")
        if record["target"] in {account["protectedGroup"], account["rejectGroup"]}:
            raise RuntimeError("INI MVP ownership-override rules must not target the protected or reject group")
    groups = validate_ini_mvp_groups(value["groups"])
    group_names = {str(group["name"]) for group in groups}
    if group_names.intersection(external_groups):
        raise RuntimeError("INI MVP plan groups must not collide with external groups")
    resolvable_groups = group_names | set(external_groups)
    for record in [*before_legacy, *after_legacy]:
        if record["target"] not in resolvable_groups:
            raise RuntimeError("INI MVP rule targets must resolve to plan or external groups")
    for group in groups:
        for candidate in cast(list[dict[str, object]], group["candidates"]):
            if candidate["kind"] == "group-ref" and candidate["value"] not in resolvable_groups:
                raise RuntimeError("INI MVP group references must resolve to plan or external groups")
    validate_ini_mvp_group_graph(groups, group_names)
    protected_group = next((group for group in groups if str(group["name"]) == account["protectedGroup"]), None)
    protected_candidates = None if protected_group is None else cast(list[dict[str, object]], protected_group["candidates"])
    if (
        protected_group is None
        or protected_candidates is None
        or len(protected_candidates) < 2
        or protected_candidates[0] != {"kind": "group-ref", "value": account["rejectGroup"]}
        or any(candidate.get("kind") != "group-ref" for candidate in protected_candidates[1:])
    ):
        raise RuntimeError("INI MVP protected group must be reject-first plus stable group-refs")
    for group in groups:
        candidates = cast(list[dict[str, object]], group["candidates"])
        if any(candidate["kind"] == "node-filter" for candidate in candidates):
            if len(candidates) != 2 or candidates[0] != {"kind": "group-ref", "value": account["rejectGroup"]} or candidates[1]["kind"] != "node-filter":
                raise RuntimeError("INI MVP stable group must be REJECT-first with exactly one node filter")
    validated = cast(IniMvpPlan, value)
    _INI_MVP_CACHE[plan_path] = (stat.st_mtime_ns, stat.st_size, copy.deepcopy(validated))
    return validated

def validate_ini_mvp_rules(value: object, section: str) -> list[dict[str, object]]:
    if not isinstance(value, list):
        raise RuntimeError(f"INI MVP {section} rules must be a list")
    records: list[dict[str, object]] = []
    seen: set[tuple[object, ...]] = set()
    for record in value:
        if not isinstance(record, dict) or not isinstance(record.get("kind"), str) or not isinstance(record.get("target"), str) or not record["target"]:
            raise RuntimeError(f"INI MVP {section} has an invalid rule record")
        if record["kind"] == "remote-classical":
            if set(record) != {"kind", "target", "url", "interval"} or not isinstance(record.get("url"), str) or type(record.get("interval")) is not int or record["interval"] <= 0:
                raise RuntimeError(f"INI MVP {section} has an invalid remote rule")
            parsed_url = urlparse(record["url"])
            if parsed_url.scheme != "https" or not parsed_url.netloc or parsed_url.username or parsed_url.password or parsed_url.query or parsed_url.fragment:
                raise RuntimeError(f"INI MVP {section} URL must be credential-free HTTPS")
            key = (record["kind"], record["target"], record["url"], record["interval"])
        elif record["kind"] == "geosite":
            if set(record) != {"kind", "target", "value"} or not isinstance(record.get("value"), str) or not record["value"]:
                raise RuntimeError(f"INI MVP {section} has an invalid GEOSITE rule")
            key = (record["kind"], record["target"], record["value"])
        else:
            raise RuntimeError(f"INI MVP {section} rule kind is unsupported")
        if key in seen:
            raise RuntimeError(f"INI MVP {section} has duplicate rule records")
        seen.add(key)
        records.append(record)
    return records

def validate_ini_mvp_groups(value: object) -> list[dict[str, object]]:
    if not isinstance(value, list) or not value:
        raise RuntimeError("INI MVP groups must be a non-empty list")
    groups: list[dict[str, object]] = []
    names: set[str] = set()
    for group in value:
        if not isinstance(group, dict) or set(group) != {"kind", "name", "candidates"} or group.get("kind") != "select" or not isinstance(group.get("name"), str) or not group["name"] or not isinstance(group.get("candidates"), list) or not group["candidates"]:
            raise RuntimeError("INI MVP group has an invalid shape")
        if group["name"] in names:
            raise RuntimeError("INI MVP group names must be unique")
        names.add(str(group["name"]))
        candidates: list[dict[str, object]] = []
        candidate_keys: set[tuple[str, str]] = set()
        for candidate in group["candidates"]:
            if not isinstance(candidate, dict) or set(candidate) != {"kind", "value"} or candidate.get("kind") not in {"group-ref", "node-filter"} or not isinstance(candidate.get("value"), str) or not candidate["value"]:
                raise RuntimeError("INI MVP group has an invalid candidate")
            key = (candidate["kind"], candidate["value"])
            if key in candidate_keys:
                raise RuntimeError("INI MVP group candidates must be unique")
            candidate_keys.add(key)
            candidates.append(candidate)
        if any(candidate["kind"] == "node-filter" for candidate in candidates) and candidates[0]["kind"] != "group-ref":
            raise RuntimeError("INI MVP filtered select groups must start with a REJECT group reference")
        groups.append(group)
    return groups

def validate_ini_mvp_group_graph(groups: list[dict[str, object]], group_names: set[str]) -> None:
    """Reject recursive group references; external groups are terminal leaves."""
    graph = {
        str(group["name"]): [
            candidate["value"]
            for candidate in cast(list[dict[str, object]], group["candidates"])
            if candidate["kind"] == "group-ref" and candidate["value"] in group_names
        ]
        for group in groups
    }
    visiting: set[str] = set()
    visited: set[str] = set()

    def visit(name: str) -> None:
        if name in visiting:
            raise RuntimeError("INI MVP group reference graph must be acyclic")
        if name in visited:
            return
        visiting.add(name)
        for target in cast(list[str], graph[name]):
            visit(target)
        visiting.remove(name)
        visited.add(name)

    for name in group_names:
        visit(name)
