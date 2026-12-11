from __future__ import annotations

from . import settings as _settings
from .catalog import load_catalog
from .io_utils import load_yaml_unique


def load_process_rule_source() -> dict[str, list[str]]:
    if not _settings.process_rules_enabled():
        return {}

    source_path = _settings.AI_CATALOGS_DIR / "process-rules.yaml"
    if not source_path.exists():
        raise FileNotFoundError(
            f"Missing process rules source: {source_path}. "
            "Create internal/config/ai-routing/catalogs/process-rules.yaml before enabling process rules."
        )

    raw = load_yaml_unique(source_path)
    if raw is None:
        return {}
    if not isinstance(raw, dict):
        raise RuntimeError(f"Process rules source must be a mapping: {source_path}")

    categories: dict[str, list[str]] = {}
    for key, values in raw.items():
        if not isinstance(key, str) or not key.strip():
            raise RuntimeError(f"Invalid process rules category key: {key!r}")
        if values is None:
            categories[key] = []
            continue
        if not isinstance(values, list) or any(not isinstance(item, str) or not item.strip() for item in values):
            raise RuntimeError(f"Process rules category {key!r} must be a list of strings")
        categories[key] = [item.strip() for item in values]
    return categories


def dedupe_process_names(process_rules: dict[str, list[str]]) -> dict[str, list[str]]:
    seen: set[str] = set()
    deduped: dict[str, list[str]] = {}
    for spec in load_catalog().process_rulesets:
        names = process_rules.get(spec.key, [])
        unique_names: list[str] = []
        for name in sorted(names, key=str.casefold):
            key = name.casefold()
            if key in seen:
                continue
            seen.add(key)
            unique_names.append(name)
        deduped[spec.key] = unique_names
    return deduped
