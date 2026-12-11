#!/usr/bin/env python3
"""Compile canonical AI routing + guard config into openclash-guard runtime JSON."""
from __future__ import annotations

import argparse
import functools
import hashlib
import ipaddress
import json
import re
import sys
from pathlib import Path
from typing import Any, Iterable, Mapping

import yaml

_PACKAGE_ROOT = Path(__file__).resolve().parent
if str(_PACKAGE_ROOT) not in sys.path:
    sys.path.insert(0, str(_PACKAGE_ROOT))

from ai_profiles.distribution import load_distribution  # noqa: E402
from ai_profiles.io_utils import atomic_write_text, make_unique_yaml_loader  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
AI_ROUTING_DIR = ROOT / "internal" / "config" / "ai-routing" / "core"
AI_CATALOGS_DIR = ROOT / "internal" / "config" / "ai-routing" / "catalogs"
GUARD_CONFIG_DIR = ROOT / "internal" / "config" / "openclash-guard"
SCHEMA_PATH = ROOT / "internal" / "schemas" / "openclash-guard-runtime.schema.json"
OUTPUT_PATH = ROOT / "cfg" / "runtime" / "openclash-guard.json"
TEMPLATES_OUTPUT_PATH = ROOT / "cfg" / "runtime" / "openclash-guard-templates.json"
DISTRIBUTION_PATH = AI_CATALOGS_DIR / "distribution.json"

SCHEMA_VERSION = 1
PROTECTED_UDP_PORT = 443
DEFAULT_GEO_CACHE_TTL = 300
CORE_FRAGMENT_FILE = re.compile(r"^\d{2}-.*\.ya?ml$", re.IGNORECASE)
ID_RE = re.compile(r"^[a-z][a-z0-9-]*$")
SECRET_KEY_RE = re.compile(r"^(api[_-]?key|token|password|secret|authorization|access[_-]?key|private[_-]?key)$", re.IGNORECASE)
SKIP_ROUTE_KINDS = frozenset({"direct", "reject"})
REGION_ROUTE_KINDS = frozenset({"region-auto", "region-stable"})
KNOWN_ROUTE_KINDS = SKIP_ROUTE_KINDS | REGION_ROUTE_KINDS | frozenset({"pinned-egress"})
QUIC_VALUES = frozenset({"proxy-or-reject", "allow", "reject"})
FAIL_MODES = frozenset({"reject", "allow"})
DEPENDENCY_ROLES = frozenset({"control", "auth", "api", "media", "storage", "cdn", "websocket", "stream", "optional"})
DEPENDENCY_ROUTE_POLICIES = frozenset({"inherit", "direct", "explicit-route", "compatible-route", "reject"})
MATCHER_GRANULARITIES = frozenset({"path", "host"})
TEMPLATE_SEVERITIES = frozenset({"info", "medium", "high"})
TEMPLATE_CONFIDENCES = frozenset({"low", "medium", "high"})
MATCHER_OPS = frozenset({"eq", "ne", "in", "contains", "gte", "lte", "exists"})
MATCHER_COMBINATORS = frozenset({"all", "any", "not"})
KNOWN_ENV_PATHS = frozenset({
    "openclash.installed", "openclash.enabled", "openclash.running", "openclash.healthy",
    "dns.backend", "dns.dnsmasqEnabled", "dns.dnsmasqRunning", "dns.adguardhomeEnabled",
    "dns.adguardhomeRunning", "dns.domainSetBackend", "network.ipv6", "network.directRegion",
    "proxy.healthy", "proxy.region", "gaming.clients.count", "gaming.clients.items",
    "gaming.blanketUdpBypassDetected", "nft.available", "dependency.requiredFailure",
})
APPLY_BOOL_KEYS = frozenset({
    "guard.kill_switch", "guard.dns_kill_switch", "gaming.blanket_udp_bypass",
    "gaming.protect_udp_443", "policy.refresh",
})
KNOWN_TEMPLATE_APPLY_KEYS = APPLY_BOOL_KEYS | frozenset({"dns.ownership", "mode"})
SERVICE_FACT_KEYS = frozenset({
    "allowedregions", "allowedroutes", "domainsuffixes", "geosite",
    "matchers", "protectionclass", "regions", "routetargets", "services",
})
APPLY_MODE_VALUES = frozenset({"auto", "strict", "manual"})
_TYPE_CHECKS = {
    "object": lambda v: isinstance(v, dict),
    "array": lambda v: isinstance(v, list),
    "string": lambda v: isinstance(v, str),
    "boolean": lambda v: isinstance(v, bool),
    "integer": lambda v: isinstance(v, int) and not isinstance(v, bool),
    "number": lambda v: isinstance(v, (int, float)) and not isinstance(v, bool),
    "null": lambda v: v is None,
}
_TYPE_NAMES = {type(None): "null", bool: "boolean", int: "integer", float: "number", str: "string", list: "array", dict: "object"}


class DuplicateKeyError(RuntimeError):
    """YAML mapping declared the same key twice."""


UniqueKeyLoader = make_unique_yaml_loader(DuplicateKeyError)


def _req_map(val: object, msg: str) -> dict[str, Any]:
    if not isinstance(val, dict):
        raise RuntimeError(msg)
    return val


def _req_str(val: object, msg: str, *, strip: bool = False) -> str:
    if not isinstance(val, str) or not (val.strip() if strip else val):
        raise RuntimeError(msg)
    return val.strip() if strip else val


def _req_int(val: object, field: str) -> int:
    if isinstance(val, bool) or not isinstance(val, int):
        raise RuntimeError(f"{field} must be an integer")
    return val


def _req_bool(val: object, msg: str) -> bool:
    if not isinstance(val, bool):
        raise RuntimeError(msg)
    return val


def _require_id(val: object, field: str) -> str:
    if not isinstance(val, str) or not ID_RE.fullmatch(val):
        raise RuntimeError(f"{field} must match {ID_RE.pattern}: {val!r}")
    return val


def _unique(values: Iterable[str]) -> list[str]:
    return list(dict.fromkeys(values))


def _refuse_keys(val: object, refused: re.Pattern[str] | frozenset[str], label: str, source: Path | str, normalize: bool = False, path: tuple[str, ...] = ()) -> None:
    if isinstance(val, dict):
        for k, item in val.items():
            kt = str(k)
            here = path + (kt,)
            hit = kt.replace("-", "").replace("_", "").lower() in refused if normalize else bool(refused.match(kt))  # type: ignore[arg-type]
            if hit:
                raise RuntimeError(f"{label} ({'.'.join(here)}) in {source}" if normalize else f"refusing secret field {'.'.join(here)} in {source}")
            _refuse_keys(item, refused, label, source, normalize, here)
    elif isinstance(val, list):
        for i, item in enumerate(val):
            _refuse_keys(item, refused, label, source, normalize, path + (str(i),))


def _refuse_secrets(value: object, source: Path | str) -> None:
    _refuse_keys(value, SECRET_KEY_RE, "refusing secret field", source, False)


def _refuse_service_facts(value: object, source: str) -> None:
    _refuse_keys(value, SERVICE_FACT_KEYS, "templates must not copy service/region facts", source, True)


def load_yaml_mapping(path: Path) -> dict[str, Any]:
    try:
        raw = path.read_text(encoding="utf-8")
    except OSError as exc:
        raise RuntimeError(f"unable to read {path}") from exc
    try:
        loaded = yaml.load(raw, Loader=UniqueKeyLoader)
    except DuplicateKeyError as exc:
        raise RuntimeError(f"{path}: {exc}") from exc
    except yaml.YAMLError as exc:
        raise RuntimeError(f"invalid YAML: {path}") from exc
    if loaded is None:
        return {}
    doc = _req_map(loaded, f"expected a mapping in {path}")
    _refuse_secrets(doc, path)
    return doc


def load_ai_routing(directory: Path) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any]]:
    if not directory.is_dir():
        raise RuntimeError(f"AI routing directory does not exist: {directory}")
    fragments = sorted(p for p in directory.iterdir() if p.is_file() and CORE_FRAGMENT_FILE.match(p.name))
    if not fragments:
        raise RuntimeError(f"no numbered routing fragments (NN-*.yaml) in {directory}")
    sections: dict[str, dict[str, Any]] = {"routeTargets": {}, "protectionClasses": {}, "services": {}}
    for path in fragments:
        for sec, val in load_yaml_mapping(path).items():
            if sec not in sections:
                continue
            dest = sections[sec]
            for item_id, item in _req_map(val, f"{sec} must be a mapping in {path}").items():
                key = str(item_id)
                if key in dest:
                    raise RuntimeError(f"duplicate {sec} id {key!r} in {path}")
                dest[key] = item
    for sec, store in sections.items():
        if not store:
            raise RuntimeError(f"{sec} missing from numbered fragments in {directory}")
    return sections["routeTargets"], sections["protectionClasses"], sections["services"]


def load_services_json(path: Path) -> dict[str, dict[str, Any]]:
    if not path.exists():
        return {}
    try:
        loaded = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise RuntimeError(f"unable to read services catalog: {path}") from exc
    _refuse_secrets(loaded, path)
    records = _req_map(loaded, f"services catalog must be an object: {path}").get("services", [])
    if not isinstance(records, list):
        raise RuntimeError(f"services catalog services must be a list: {path}")
    by_id: dict[str, dict[str, Any]] = {}
    for i, rec in enumerate(records):
        rec_map = _req_map(rec, f"services catalog entry {i} must be an object")
        sid = _req_str(rec_map.get("id"), f"services catalog entry {i} is missing id")
        if sid in by_id:
            raise RuntimeError(f"duplicate service id {sid!r} in {path}")
        by_id[sid] = rec_map
    return by_id


def load_guard_config(directory: Path) -> dict[str, Any]:
    if not directory.is_dir():
        raise RuntimeError(f"openclash-guard config directory does not exist: {directory}")
    files = sorted(p for p in directory.iterdir() if p.is_file() and p.suffix in {".yaml", ".yml"})
    if not files:
        raise RuntimeError(f"no YAML files in {directory}")
    merged: dict[str, Any] = {}
    for path in files:
        for k, v in load_yaml_mapping(path).items():
            if k in merged:
                raise RuntimeError(f"duplicate guard config key {k!r} in {path}")
            merged[k] = v
    for req in ("nft", "gaming", "geoProviders"):
        if req not in merged:
            raise RuntimeError(f"openclash-guard config missing {req} in {directory}")
    return merged


def _ports(values: object, field: str) -> list[int]:
    if values is None:
        return []
    if not isinstance(values, list):
        raise RuntimeError(f"{field} must be a list")
    ports: set[int] = set()
    for val in values:
        p = _req_int(val, field)
        if not 1 <= p <= 65535:
            raise RuntimeError(f"{field} port out of range: {p}")
        ports.add(p)
    return sorted(ports)


def _port_ranges(values: object, field: str) -> list[int]:
    if values is None:
        return []
    if not isinstance(values, list):
        raise RuntimeError(f"{field} must be a list")
    ports: set[int] = set()
    for i, val in enumerate(values):
        f = f"{field}[{i}]"
        if not isinstance(val, list) or len(val) != 2:
            raise RuntimeError(f"{f} must be [start, end]")
        s, e = _req_int(val[0], f"{f}[0]"), _req_int(val[1], f"{f}[1]")
        if not (1 <= s <= 65535 and 1 <= e <= 65535):
            raise RuntimeError(f"{f} port out of range: {s}-{e}")
        if s > e:
            raise RuntimeError(f"{f} start must be <= end: {s}-{e}")
        ports.update(range(s, e + 1))
    return sorted(ports)


def _cidrs(values: object, field: str) -> list[str]:
    if values is None:
        return []
    if not isinstance(values, list):
        raise RuntimeError(f"{field} must be a list")
    seen: set[str] = set()
    for val in values:
        c = _req_str(val, f"{field} entries must be non-empty strings")
        try:
            ipaddress.ip_network(c, strict=True)
        except ValueError as exc:
            raise RuntimeError(f"invalid CIDR in {field}: {c}") from exc
        seen.add(c)
    return sorted(seen)


def compile_protection_class(class_id: str, spec: object) -> dict[str, Any]:
    m = _req_map(spec, f"protection class {class_id} must be a mapping")
    if "directAllowed" not in m:
        raise RuntimeError(f"protection class {class_id} is missing directAllowed")
    direct = _req_bool(m["directAllowed"], f"protection class {class_id} directAllowed must be a boolean")
    ks = _req_bool(m.get("firewallKillSwitch", False), f"protection class {class_id} firewallKillSwitch must be a boolean")
    fail_mode = m["failMode"] if "failMode" in m else ("reject" if (ks or not direct) else "allow")
    if fail_mode not in FAIL_MODES:
        raise RuntimeError(f"protection class {class_id} has invalid failMode: {fail_mode!r}")
    if ks and fail_mode != "reject":
        raise RuntimeError(f"protection class {class_id} firewallKillSwitch requires failMode=reject")
    quic = m["quic"] if "quic" in m else ("allow" if direct else "proxy-or-reject")
    if quic not in QUIC_VALUES:
        raise RuntimeError(f"protection class {class_id} has invalid quic: {quic!r}")
    return {"directAllowed": direct, "failMode": fail_mode, "quic": quic, "firewallKillSwitch": ks}


def allowed_regions_for_routes(service_id: str, allowed_routes: object, route_targets: Mapping[str, Any]) -> list[str]:
    if not isinstance(allowed_routes, list) or not allowed_routes:
        raise RuntimeError(f"service {service_id} allowedRoutes must be a non-empty list")
    regions: list[str] = []
    for rid in allowed_routes:
        _req_str(rid, f"service {service_id} allowedRoutes entries must be strings")
        if rid not in route_targets:
            raise RuntimeError(f"service {service_id} references unknown route: {rid}")
        target = _req_map(route_targets[rid], f"route target {rid} must be a mapping")
        kind = target.get("kind")
        if not isinstance(kind, str) or kind not in KNOWN_ROUTE_KINDS:
            raise RuntimeError(f"service {service_id} references unknown route kind {kind!r} ({rid})")
        if kind in SKIP_ROUTE_KINDS:
            continue
        reg = target.get("region")
        if isinstance(reg, str) and reg:
            regions.append(_require_id(reg, f"route target {rid} region"))
        elif kind != "pinned-egress":
            raise RuntimeError(f"route target {rid} is missing region")
    return _unique(regions)


def compile_matchers(record: Mapping[str, Any] | None) -> dict[str, list[str]]:
    if record is None:
        return {"geosite": [], "domainSuffixes": []}
    upstream, payload = record.get("upstreamRules") or [], record.get("payload") or []
    if not isinstance(upstream, list):
        raise RuntimeError("upstreamRules must be a list")
    if not isinstance(payload, list):
        raise RuntimeError("payload must be a list")
    geosite = _unique(r["value"] for r in upstream if isinstance(r, dict) and r.get("kind") == "geosite" and isinstance(r.get("value"), str) and r["value"])
    suffixes = _unique(
        rest.split(",", 1)[0].strip().lower()
        for line in payload if isinstance(line, str)
        for kind, _, rest in [line.partition(",")]
        if kind.strip().upper() == "DOMAIN-SUFFIX" and rest.split(",", 1)[0].strip()
    )
    return {"geosite": geosite, "domainSuffixes": suffixes}


def compile_dependencies(spec: object, service_id: str) -> list[dict[str, Any]]:
    if spec is None:
        return []
    if not isinstance(spec, list):
        raise RuntimeError(f"service {service_id} dependencies must be a list")
    out: list[dict[str, Any]] = []
    seen: set[str] = set()
    for i, raw in enumerate(spec):
        m = _req_map(raw, f"service {service_id} dependencies[{i}] must be a mapping")
        did = _require_id(m.get("id"), f"service {service_id} dependency id")
        if did in seen:
            raise RuntimeError(f"service {service_id} has duplicate dependency id: {did}")
        seen.add(did)
        host = _req_str(m.get("host"), f"service {service_id} dependency {did} host must be non-empty")
        path = m.get("path", "/")
        if not isinstance(path, str) or not path.startswith("/"):
            raise RuntimeError(f"service {service_id} dependency {did} path must start with /")
        role = m.get("role")
        if role not in DEPENDENCY_ROLES:
            raise RuntimeError(f"service {service_id} dependency {did} has invalid role: {role!r}")
        required = _req_bool(m.get("required", False), f"service {service_id} dependency {did} required must be boolean")
        rp = m.get("routePolicy", "inherit")
        if rp not in DEPENDENCY_ROUTE_POLICIES:
            raise RuntimeError(f"service {service_id} dependency {did} has invalid routePolicy: {rp!r}")
        matcher = _req_map(m.get("matcher", {}), f"service {service_id} dependency {did} matcher must be a mapping")
        desired, avail = matcher.get("desiredGranularity", "host"), matcher.get("availableGranularity", "host")
        if desired not in MATCHER_GRANULARITIES or avail not in MATCHER_GRANULARITIES:
            raise RuntimeError(f"service {service_id} dependency {did} has invalid matcher granularity")
        exp = _req_bool(matcher.get("scopeExpansion", desired != avail), f"service {service_id} dependency {did} scopeExpansion must be boolean")
        out.append({"id": did, "host": host, "path": path, "role": role, "required": required, "routePolicy": rp,
                    "matcher": {"desiredGranularity": desired, "availableGranularity": avail, "scopeExpansion": exp}})
    return out


def compile_nft(spec: object) -> dict[str, str]:
    m = _req_map(spec, "nft config must be a mapping")
    family = m.get("family")
    if family not in {"inet", "ip", "ip6"}:
        raise RuntimeError(f"nft.family must be inet, ip, or ip6: {family!r}")
    return {"family": family, "table": _req_str(m.get("table"), "nft.table must be a non-empty string"),
            "commentPrefix": _req_str(m.get("commentPrefix"), "nft.commentPrefix must be a non-empty string")}


def compile_gaming(spec: object) -> dict[str, Any]:
    m = _req_map(spec, "gaming config must be a mapping")
    if "udpPorts" in m:
        raise RuntimeError("gaming.udpPorts is ambiguous; use gaming.udpSourcePorts and gaming.udpDestinationPorts")
    protected = sorted({*_ports(m.get("protectedUdpPorts"), "gaming.protectedUdpPorts"), PROTECTED_UDP_PORT})
    pset = set(protected)
    src = sorted({*_ports(m.get("udpSourcePorts"), "gaming.udpSourcePorts"), *_port_ranges(m.get("udpSourcePortRanges"), "gaming.udpSourcePortRanges")})
    dst = [p for p in sorted({*_ports(m.get("udpDestinationPorts"), "gaming.udpDestinationPorts"), *_port_ranges(m.get("udpDestinationPortRanges"), "gaming.udpDestinationPortRanges")}) if p not in pset]
    tcp = [p for p in _ports(m.get("tcpPorts"), "gaming.tcpPorts") if p not in pset]
    return {"udpSourcePorts": src, "udpDestinationPorts": dst, "udpPorts": dst, "tcpPorts": tcp,
            "protectedUdpPorts": protected, "destinationCidrs": _cidrs(m.get("destinationCidrs"), "gaming.destinationCidrs")}


def compile_geo_providers(spec: object) -> list[dict[str, Any]]:
    if not isinstance(spec, list):
        raise RuntimeError("geoProviders must be a list")
    providers: list[dict[str, Any]] = []
    seen: set[str] = set()
    for i, raw in enumerate(spec):
        m = _req_map(raw, f"geoProviders[{i}] must be a mapping")
        pid = _require_id(m.get("id"), f"geoProviders[{i}].id")
        if pid in seen:
            raise RuntimeError(f"duplicate geo provider id: {pid}")
        seen.add(pid)
        url = m.get("url")
        if not isinstance(url, str) or not url.startswith("https://"):
            raise RuntimeError(f"geo provider {pid} url must be https")
        timeout = _req_int(m.get("timeoutSeconds"), f"geoProviders[{i}].timeoutSeconds")
        if not 1 <= timeout <= 60:
            raise RuntimeError(f"geo provider {pid} timeoutSeconds out of range")
        ttl = _req_int(m["cacheTtlSeconds"], f"geoProviders[{i}].cacheTtlSeconds") if "cacheTtlSeconds" in m else DEFAULT_GEO_CACHE_TTL
        if not 1 <= ttl <= 86400:
            raise RuntimeError(f"geo provider {pid} cacheTtlSeconds out of range")
        fields = _req_map(m.get("fields"), f"geo provider {pid} fields must be a mapping")
        extra = set(fields) - {"ip", "country", "asn"}
        if extra:
            raise RuntimeError(f"geo provider {pid} has unsupported field mappings: {sorted(extra)}")
        compiled_fields = {}
        for k in ("ip", "country", "asn"):
            if k in fields:
                compiled_fields[k] = _req_str(fields[k], f"geo provider {pid} fields.{k} must be a string")
            elif k != "asn":
                raise RuntimeError(f"geo provider {pid} fields.{k} is required")
        providers.append({"id": pid, "url": url, "timeoutSeconds": timeout, "cacheTtlSeconds": ttl, "fields": compiled_fields})
    providers.sort(key=lambda item: item["id"])
    return providers


def compile_distribution_sources(path: Path = DISTRIBUTION_PATH) -> dict[str, dict[str, Any]]:
    dist = load_distribution(path)
    return {
        c.id: {"type": c.type, "baseUrl": c.base_url.replace("{repository}", dist.repository).replace("{version}", dist.default_ref),
               "priority": c.priority, "enabled": c.enabled, "healthCheck": c.health_check, "immutableRevisionSupport": c.immutable_revision_support}
        for c in sorted(dist.channels, key=lambda item: item.id)
    }


def compile_when(node: object, field: str) -> dict[str, Any]:
    m = _req_map(node, f"{field} must be a mapping")
    keys = set(m)
    combos = keys & MATCHER_COMBINATORS
    if combos:
        if extra := keys - MATCHER_COMBINATORS:
            raise RuntimeError(f"{field} has extra keys: {sorted(extra)}")
        if len(combos) != 1:
            raise RuntimeError(f"{field} must use exactly one of all/any/not")
        comb = next(iter(combos))
        child = m[comb]
        if comb in {"all", "any"}:
            if not isinstance(child, list) or not child:
                raise RuntimeError(f"{field}.{comb} must be a non-empty list")
            return {comb: [compile_when(item, f"{field}.{comb}[{i}]") for i, item in enumerate(child)]}
        return {"not": compile_when(_req_map(child, f"{field}.not must be a mapping"), f"{field}.not")}
    if "path" not in m:
        raise RuntimeError(f"{field} must declare path or a combinator")
    path = _req_str(m.get("path"), f"{field} path must be a non-empty string")
    if path not in KNOWN_ENV_PATHS:
        raise RuntimeError(f"{field} references unknown environment path: {path}")
    if extra := keys - {"path"} - MATCHER_OPS:
        raise RuntimeError(f"{field} has unknown matcher keys: {sorted(extra)}")
    ops = keys & MATCHER_OPS
    if len(ops) != 1:
        raise RuntimeError(f"{field} must declare exactly one matcher operator")
    op = next(iter(ops))
    raw = m[op]
    if op in {"eq", "ne"} and not isinstance(raw, (bool, str, int)):
        raise RuntimeError(f"{field}.{op} must be a boolean, string, or integer")
    elif op == "in":
        if not isinstance(raw, list) or not raw:
            raise RuntimeError(f"{field}.in must be a non-empty list")
        for i, item in enumerate(raw):
            if not isinstance(item, (bool, str, int)):
                raise RuntimeError(f"{field}.in[{i}] must be a boolean, string, or integer")
    elif op == "contains" and (isinstance(raw, bool) or not isinstance(raw, (str, int))):
        raise RuntimeError(f"{field}.contains must be a string or integer")
    elif op in {"gte", "lte"}:
        _req_int(raw, f"{field}.{op}")
    elif op == "exists":
        _req_bool(raw, f"{field}.exists must be a boolean")
    return {"path": path, op: list(raw) if op == "in" else raw}


def compile_apply(spec: object, field: str) -> dict[str, Any]:
    m = _req_map(spec, f"{field} must be a non-empty mapping")
    if not m:
        raise RuntimeError(f"{field} must be a non-empty mapping")
    compiled: dict[str, Any] = {}
    for k, val in m.items():
        ak = str(k)
        if ak not in KNOWN_TEMPLATE_APPLY_KEYS:
            raise RuntimeError(f"{field} has unknown apply key: {ak}")
        if ak in compiled:
            raise RuntimeError(f"{field} duplicate apply key: {ak}")
        if ak in APPLY_BOOL_KEYS:
            _req_bool(val, f"{field}.{ak} must be a boolean")
            if ak == "gaming.blanket_udp_bypass" and val is True:
                raise RuntimeError(f"{field}.{ak} cannot enable blanket UDP bypass")
            if ak == "gaming.protect_udp_443" and val is False:
                raise RuntimeError(f"{field}.{ak} cannot disable UDP/443 protection")
        elif ak == "dns.ownership" and val != "preserve":
            raise RuntimeError(f"{field}.{ak} must be 'preserve'")
        elif ak == "mode" and val not in APPLY_MODE_VALUES:
            raise RuntimeError(f"{field}.{ak} must be one of {sorted(APPLY_MODE_VALUES)}")
        compiled[ak] = val
    return compiled


def compile_templates(spec: object) -> dict[str, Any]:
    m = _req_map(spec, "templates must be a non-empty mapping")
    if not m:
        raise RuntimeError("templates must be a non-empty mapping")
    compiled: dict[str, Any] = {}
    for raw_id, item in m.items():
        tid = _require_id(raw_id, "template id")
        if tid in compiled:
            raise RuntimeError(f"duplicate template id: {tid}")
        tm = _req_map(item, f"template {tid} must be a mapping")
        if extra := set(tm) - {"title", "description", "when", "recommendation", "apply"}:
            raise RuntimeError(f"template {tid} has unknown keys: {sorted(extra)}")
        rec = _req_map(tm.get("recommendation"), f"template {tid} recommendation must be a mapping")
        if extra := set(rec) - {"severity", "confidence", "reason", "risk"}:
            raise RuntimeError(f"template {tid} recommendation has unknown keys: {sorted(extra)}")
        if rec.get("severity") not in TEMPLATE_SEVERITIES:
            raise RuntimeError(f"template {tid} has invalid severity: {rec.get('severity')!r}")
        if rec.get("confidence") not in TEMPLATE_CONFIDENCES:
            raise RuntimeError(f"template {tid} has invalid confidence: {rec.get('confidence')!r}")
        compiled[tid] = {
            "title": _req_str(tm.get("title"), f"template {tid} title must be a non-empty string", strip=True),
            "description": _req_str(tm.get("description"), f"template {tid} description must be a non-empty string", strip=True),
            "when": compile_when(tm.get("when"), f"template {tid} when"),
            "recommendation": {
                "severity": rec["severity"], "confidence": rec["confidence"],
                "reason": _req_str(rec.get("reason"), f"template {tid} reason must be a non-empty string", strip=True),
                "risk": _req_str(rec.get("risk"), f"template {tid} risk must be a non-empty string", strip=True),
            },
            "apply": compile_apply(tm.get("apply"), f"template {tid} apply"),
        }
    _refuse_service_facts(compiled, "templates")
    return compiled


def compile_openclash_guard_templates(*, guard_config_dir: Path = GUARD_CONFIG_DIR, guard: Mapping[str, Any] | None = None) -> dict[str, Any]:
    resolved = guard if guard is not None else load_guard_config(guard_config_dir)
    if "templates" not in resolved:
        raise RuntimeError(f"openclash-guard config missing templates in {guard_config_dir}")
    doc: dict[str, Any] = {"schemaVersion": SCHEMA_VERSION, "templates": compile_templates(resolved["templates"])}
    _refuse_secrets(doc, "templates document")
    _refuse_service_facts(doc["templates"], "templates document")
    return doc


def compile_services(services: Mapping[str, Any], classes: Mapping[str, Any], routes: Mapping[str, Any], matchers: Mapping[str, Mapping[str, Any]]) -> dict[str, Any]:
    compiled: dict[str, Any] = {}
    for sid in sorted(services):
        _require_id(sid, "service id")
        spec = _req_map(services[sid], f"service {sid} must be a mapping")
        cid = _req_str(spec.get("protectionClass"), f"service {sid} is missing protectionClass")
        if cid not in classes:
            raise RuntimeError(f"service {sid} references unknown protection class: {cid}")
        compiled[sid] = {
            "protectionClass": cid,
            "allowedRegions": allowed_regions_for_routes(sid, spec.get("allowedRoutes"), routes),
            "matchers": compile_matchers(matchers.get(sid)),
            "dependencies": compile_dependencies(spec.get("dependencies"), sid),
        }
    return compiled


@functools.lru_cache(maxsize=64)
def _compiled_pattern(pattern: str) -> re.Pattern[str]:
    return re.compile(pattern)


def _deref(schema: Any, root: Mapping[str, Any], seen: frozenset[str] = frozenset()) -> Any:
    if not isinstance(schema, dict) or "$ref" not in schema:
        return schema
    ref = str(schema["$ref"])
    if not ref.startswith("#/"):
        raise RuntimeError(f"unsupported $ref: {ref}")
    if ref in seen:
        raise RuntimeError(f"cyclic $ref: {ref}")
    node: Any = root
    for part in ref[2:].split("/"):
        p = part.replace("~1", "/").replace("~0", "~")
        if not isinstance(node, dict) or p not in node:
            raise RuntimeError(f"unresolved $ref: {ref}")
        node = node[p]
    if not isinstance(node, dict):
        return node
    merged = {**node, **{k: v for k, v in schema.items() if k != "$ref"}}
    return merged if "$ref" not in merged else _deref(merged, root, seen | {ref})


def _validate(inst: object, raw_schema: Any, root: Mapping[str, Any], loc: tuple[str, ...]) -> None:
    schema = _deref(raw_schema, root)
    path = "/" + "/".join(loc) if loc else "/"
    if not isinstance(schema, dict):
        raise RuntimeError(f"invalid schema at {path}")
    t = schema.get("type")
    if isinstance(t, str) and not _TYPE_CHECKS.get(t, lambda _: False)(inst):
        raise RuntimeError(f"{path}: expected {t}, got {_TYPE_NAMES.get(type(inst), type(inst).__name__)}")
    if isinstance(t, list) and not any(_TYPE_CHECKS.get(x, lambda _: False)(inst) for x in t):
        raise RuntimeError(f"{path}: expected one of {t}, got {_TYPE_NAMES.get(type(inst), type(inst).__name__)}")
    if "const" in schema and inst != schema["const"]:
        raise RuntimeError(f"{path}: expected const {schema['const']!r}")
    if "enum" in schema and inst not in schema["enum"]:
        raise RuntimeError(f"{path}: expected one of {schema['enum']}")
    if isinstance(inst, str):
        if isinstance(ml := schema.get("minLength"), int) and len(inst) < ml:
            raise RuntimeError(f"{path}: shorter than minLength {ml}")
        if isinstance(pat := schema.get("pattern"), str) and _compiled_pattern(pat).search(inst) is None:
            raise RuntimeError(f"{path}: does not match {pat}")
    if isinstance(inst, (int, float)) and not isinstance(inst, bool):
        if isinstance(lo := schema.get("minimum"), (int, float)) and inst < lo:
            raise RuntimeError(f"{path}: below minimum {lo}")
        if isinstance(hi := schema.get("maximum"), (int, float)) and inst > hi:
            raise RuntimeError(f"{path}: above maximum {hi}")
    if isinstance(inst, list):
        if isinstance(mi := schema.get("minItems"), int) and len(inst) < mi:
            raise RuntimeError(f"{path}: fewer than minItems {mi}")
        if schema.get("uniqueItems") is True:
            keys = ({(type(x), x) for x in inst} if all(isinstance(x, (str, int, float, bool, type(None))) for x in inst)
                    else {json.dumps(x, sort_keys=True, separators=(",", ":")) for x in inst})
            if len(inst) != len(keys):
                raise RuntimeError(f"{path}: items are not unique")
        if (item_schema := schema.get("items")) is not None:
            for i, item in enumerate(inst):
                _validate(item, item_schema, root, loc + (str(i),))
    if isinstance(inst, dict):
        if isinstance(req := schema.get("required"), list) and (missing := [k for k in req if k not in inst]):
            raise RuntimeError(f"{path}: missing required {missing}")
        props = schema.get("properties") if isinstance(schema.get("properties"), dict) else {}
        pnames, add = schema.get("propertyNames"), schema.get("additionalProperties", True)
        for k, v in inst.items():
            child = loc + (str(k),)
            if pnames is not None:
                _validate(k, pnames, root, child + ("$name",))
            if k in props:
                _validate(v, props[k], root, child)
            elif add is False:
                raise RuntimeError(f"{path}: additional property {k!r} is not allowed")
            elif add is not True:
                _validate(v, add, root, child)


def load_schema(path: Path = SCHEMA_PATH) -> dict[str, Any]:
    try:
        return _req_map(json.loads(path.read_text(encoding="utf-8")), f"schema must be an object: {path}")
    except (OSError, json.JSONDecodeError) as exc:
        raise RuntimeError(f"unable to read schema: {path}") from exc


def validate_runtime_document(document: Mapping[str, Any], schema: Mapping[str, Any] | None = None) -> None:
    resolved = schema if schema is not None else load_schema()
    _refuse_secrets(document, "runtime document")
    _validate(document, resolved, resolved, ())
    classes, services = document.get("protectionClasses"), document.get("services")
    if isinstance(classes, dict) and isinstance(services, dict):
        for sid, svc in services.items():
            if isinstance(svc, dict) and svc.get("protectionClass") not in classes:
                raise RuntimeError(f"service {sid} protectionClass {svc.get('protectionClass')!r} does not resolve")
    gaming = document.get("gaming")
    if isinstance(gaming, dict) and (not isinstance(gaming.get("protectedUdpPorts"), list) or PROTECTED_UDP_PORT not in gaming["protectedUdpPorts"]):
        raise RuntimeError("gaming.protectedUdpPorts must include 443")


def compile_openclash_guard_runtime(
    *,
    ai_routing_dir: Path = AI_ROUTING_DIR,
    guard_config_dir: Path = GUARD_CONFIG_DIR,
    schema_path: Path = SCHEMA_PATH,
    guard: Mapping[str, Any] | None = None,
    distribution_path: Path | None = None,
) -> dict[str, Any]:
    route_targets, protection_classes, services = load_ai_routing(ai_routing_dir)
    catalog_dir = ai_routing_dir.parent / "catalogs" if ai_routing_dir.name == "core" else ai_routing_dir
    matcher_catalog = load_services_json(catalog_dir / "services.json")
    resolved_guard = guard if guard is not None else load_guard_config(guard_config_dir)
    dist_path = distribution_path or ((catalog_dir / "distribution.json") if (catalog_dir / "distribution.json").is_file() else DISTRIBUTION_PATH)
    classes = {_require_id(cid, "protection class id"): compile_protection_class(cid, spec) for cid, spec in sorted(protection_classes.items())}
    document: dict[str, Any] = {
        "schemaVersion": SCHEMA_VERSION, "revision": "", "nft": compile_nft(resolved_guard["nft"]),
        "protectionClasses": classes, "services": compile_services(services, classes, route_targets, matcher_catalog),
        "gaming": compile_gaming(resolved_guard["gaming"]), "geoProviders": compile_geo_providers(resolved_guard["geoProviders"]),
        "distributionSources": compile_distribution_sources(dist_path),
    }
    encoded = json.dumps({**document, "revision": ""}, ensure_ascii=True, sort_keys=True, separators=(",", ":"))
    document["revision"] = hashlib.sha256(encoded.encode("utf-8")).hexdigest()
    validate_runtime_document(document, load_schema(schema_path))
    return document


def dumps_runtime(document: Mapping[str, Any]) -> str:
    return json.dumps(document, ensure_ascii=False, indent=2, sort_keys=True) + "\n"


def write_runtime(path: Path, document: Mapping[str, Any]) -> None:
    atomic_write_text(path, dumps_runtime(document), mode=0o644)


def main(argv: list[str] | None = None) -> None:
    p = argparse.ArgumentParser(description="Generate openclash-guard runtime policy JSON.")
    p.add_argument("--ai-routing-dir", type=Path, default=AI_ROUTING_DIR)
    p.add_argument("--guard-config-dir", type=Path, default=GUARD_CONFIG_DIR)
    p.add_argument("--schema", type=Path, default=SCHEMA_PATH)
    p.add_argument("--output", type=Path, default=OUTPUT_PATH)
    p.add_argument("--templates-output", type=Path, default=TEMPLATES_OUTPUT_PATH)
    args = p.parse_args(argv)
    guard = load_guard_config(args.guard_config_dir)
    write_runtime(args.output, compile_openclash_guard_runtime(ai_routing_dir=args.ai_routing_dir, guard_config_dir=args.guard_config_dir, schema_path=args.schema, guard=guard))
    write_runtime(args.templates_output, compile_openclash_guard_templates(guard_config_dir=args.guard_config_dir, guard=guard))
    for path in (args.output, args.templates_output):
        try:
            print(path.resolve().relative_to(ROOT))
        except ValueError:
            print(path)


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as exc:
        print(f"error: {exc}", file=sys.stderr)
        raise SystemExit(1) from exc
