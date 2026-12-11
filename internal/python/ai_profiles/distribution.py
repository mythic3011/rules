from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Literal

from ._validation_primitives import (
    require_bool,
    require_exact_int,
    require_https_url,
    require_non_empty_str,
    require_versioned_mapping,
)
from .io_utils import atomic_write_text

if TYPE_CHECKING:
    from .models import Catalog

DistributionKind = Literal["jsdelivr-github", "github-raw"]
VersionSource = Literal["ref", "sha"]


@dataclass(frozen=True, slots=True)
class DistributionChannel:
    id: str
    type: str
    base_url: str
    priority: int
    enabled: bool
    health_check: str | None
    immutable_revision_support: bool
    version_source: VersionSource


@dataclass(frozen=True, slots=True)
class DistributionArtifact:
    role: str
    path: str


@dataclass(frozen=True, slots=True)
class DistributionCatalog:
    repository: str
    default_ref: str
    bootstrap_alias: str
    manifest_path: str
    artifacts: tuple[DistributionArtifact, ...]
    channels: tuple[DistributionChannel, ...]

    def channel(self, channel_id: str) -> DistributionChannel:
        channel_id = {"github-raw": "raw", "jsdelivr": "cdn"}.get(channel_id, channel_id)
        for channel in self.channels:
            if channel.id == channel_id:
                return channel
        raise KeyError(f"Unknown distribution channel: {channel_id}")

    def artifact(self, role: str) -> DistributionArtifact:
        for artifact in self.artifacts:
            if artifact.role == role:
                return artifact
        raise KeyError(f"Unknown distribution artifact role: {role}")

    def channel_by_type(self, source_type: str) -> DistributionChannel:
        for channel in self.resolve():
            if channel.type == source_type:
                return channel
        raise KeyError(f"No enabled distribution source of type: {source_type}")

    def url_for(
        self,
        channel_id: str,
        path: str,
        *,
        ref: str | None = None,
        sha: str = "{sha}",
    ) -> str:
        channel = self.channel(channel_id)
        if not channel.enabled:
            raise KeyError(f"Distribution source is disabled: {channel_id}")
        version = (ref or self.default_ref) if channel.version_source == "ref" else sha
        base = channel.base_url.format(repository=self.repository, version=version)
        return f"{base.rstrip('/')}/{path.lstrip('/')}"

    def resolve(self, source_id: str = "auto") -> tuple[DistributionChannel, ...]:
        candidates = [channel for channel in self.channels if channel.enabled]
        if source_id != "auto":
            channel = self.channel(source_id)
            if not channel.enabled:
                raise KeyError(f"Distribution source is disabled: {source_id}")
            return (channel,)
        return tuple(sorted(candidates, key=lambda channel: (channel.priority, channel.id)))

    def base_url(self, channel_id: str, *, ref: str | None = None, sha: str = "{sha}") -> str:
        marker = "__artifact__"
        rendered = self.url_for(channel_id, marker, ref=ref, sha=sha)
        return rendered.removesuffix(f"/{marker}")


def _string(value: object, field: str) -> str:
    return require_non_empty_str(value, f"Distribution {field}", error_cls=RuntimeError)


def _channel(record: object, field: str) -> DistributionChannel:
    required = {"id", "type", "baseUrl", "priority", "enabled", "healthCheck", "immutableRevisionSupport", "version"}
    if not isinstance(record, dict) or set(record) != required:
        raise RuntimeError(f"Distribution channel has invalid shape: {field}")
    channel_id = _string(record.get("id"), f"{field}.id")
    source_type = _string(record.get("type"), f"{field}.type")
    base_url = require_https_url(record.get("baseUrl"), f"{field}.baseUrl", error_cls=RuntimeError)
    if "{repository}" not in base_url or "{version}" not in base_url:
        raise RuntimeError(f"Distribution source has invalid URL template: {field}.baseUrl")
    priority = require_exact_int(
        record.get("priority"), f"{field}.priority", minimum=0, error_cls=RuntimeError
    )
    enabled = require_bool(record.get("enabled"), f"{field}.enabled", error_cls=RuntimeError)
    health_check_raw = record.get("healthCheck")
    health_check = (
        require_https_url(health_check_raw, f"{field}.healthCheck", error_cls=RuntimeError)
        if health_check_raw is not None
        else None
    )
    immutable = require_bool(
        record.get("immutableRevisionSupport"),
        f"{field}.immutableRevisionSupport",
        error_cls=RuntimeError,
    )
    version = record.get("version")
    if version not in {"ref", "sha"}:
        raise RuntimeError(f"Unknown distribution version source: {field}.version")
    if source_type not in {"cdn", "github-raw", "mirror"}:
        raise RuntimeError(f"Unknown distribution source type: {field}.type")
    return DistributionChannel(channel_id, source_type, base_url, priority, enabled, health_check, immutable, version)


_DISTRIBUTION_CACHE: dict[Path, tuple[int, int, DistributionCatalog]] = {}


def clear_distribution_cache() -> None:
    _DISTRIBUTION_CACHE.clear()


def load_distribution(path: Path) -> DistributionCatalog:
    resolved = path.resolve()
    try:
        stat = resolved.stat()
    except OSError as exc:
        raise RuntimeError(f"Distribution catalog is unavailable or invalid: {path}") from exc
    cached = _DISTRIBUTION_CACHE.get(resolved)
    if cached is not None and cached[0] == stat.st_mtime_ns and cached[1] == stat.st_size:
        return cached[2]
    try:
        raw = json.loads(resolved.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise RuntimeError(f"Distribution catalog is unavailable or invalid: {path}") from exc
    value = require_versioned_mapping(
        raw,
        label=f"Distribution catalog ({path})",
        schema_version=1,
        required_keys={"schemaVersion", "repository", "defaultRef", "bootstrapAlias", "manifestPath", "artifacts", "channels"},
        error_cls=RuntimeError,
    )
    raw_channels = value.get("channels")
    if not isinstance(raw_channels, list) or not raw_channels:
        raise RuntimeError("Distribution catalog requires channels")
    channels = tuple(_channel(item, f"channels[{index}]") for index, item in enumerate(raw_channels))
    ids = [channel.id for channel in channels]
    if len(ids) != len(set(ids)):
        raise RuntimeError("Distribution channel IDs must be unique")
    required = {"rolling", "cdn", "raw", "immutable"}
    if not required.issubset(ids):
        raise RuntimeError("Distribution catalog is missing required channels")
    raw_artifacts = value.get("artifacts")
    if not isinstance(raw_artifacts, list) or not raw_artifacts:
        raise RuntimeError("Distribution catalog requires artifacts")
    artifacts: list[DistributionArtifact] = []
    for index, item in enumerate(raw_artifacts):
        if not isinstance(item, dict) or set(item) != {"role", "path"}:
            raise RuntimeError(f"Distribution artifact has invalid shape: artifacts[{index}]")
        role = _string(item.get("role"), f"artifacts[{index}].role")
        path = _string(item.get("path"), f"artifacts[{index}].path")
        if path.startswith("/") or ".." in path.split("/"):
            raise RuntimeError(f"Distribution artifact path is not relative: artifacts[{index}].path")
        artifacts.append(DistributionArtifact(role, path))
    roles = [artifact.role for artifact in artifacts]
    if len(roles) != len(set(roles)):
        raise RuntimeError("Distribution artifact roles must be unique")
    catalog = DistributionCatalog(
        repository=_string(value.get("repository"), "repository"),
        default_ref=_string(value.get("defaultRef"), "defaultRef"),
        bootstrap_alias=_string(value.get("bootstrapAlias"), "bootstrapAlias"),
        manifest_path=_string(value.get("manifestPath"), "manifestPath"),
        artifacts=tuple(artifacts),
        channels=channels,
    )
    _DISTRIBUTION_CACHE[resolved] = (stat.st_mtime_ns, stat.st_size, catalog)
    return catalog


def managed_output_paths(
    *,
    include_process_rules: bool = False,
    catalog: Catalog | None = None,
    distribution: DistributionCatalog | None = None,
) -> tuple[str, ...]:
    # Lazy import keeps settings -> distribution config loading acyclic.
    from .catalog import load_catalog
    from .settings import AI_DISTRIBUTION_PATH

    catalog = catalog or load_catalog()
    resolved_distribution = distribution or load_distribution(AI_DISTRIBUTION_PATH)
    paths: list[str] = [
        "cfg/Custom_Clash_AI.ini",
        "cfg/yaml/Custom_Clash_AI.yaml",
        "cfg/yaml/Custom_Clash_AI_Strict.yaml",
    ]
    paths.extend(f"rule/{service.file}" for service in catalog.services if service.payload)
    paths.extend(f"rule/{rule.file}" for rule in catalog.companion_rulesets)
    if include_process_rules:
        paths.extend(f"rule/{rule.file}" for rule in catalog.process_rulesets)
    paths.append(resolved_distribution.manifest_path)
    paths.extend(("setup/openclash/install.sh", "shell/lib/distribution.sh", "README.md", "docs/openclash-guard.md"))
    # Preserve semantic declaration order while removing accidental duplicates.
    return tuple(dict.fromkeys(paths))


def managed_git_pathspecs(
    *,
    include_process_rules: bool = False,
    catalog: Catalog | None = None,
    distribution: DistributionCatalog | None = None,
) -> tuple[str, ...]:
    from .catalog import load_catalog
    from .settings import AI_DISTRIBUTION_PATH

    catalog = catalog or load_catalog()
    resolved_distribution = distribution or load_distribution(AI_DISTRIBUTION_PATH)
    specs: list[str] = [
        "cfg/Custom_Clash_AI.ini",
        "cfg/yaml/Custom_Clash_AI.yaml",
        "cfg/yaml/Custom_Clash_AI_Strict.yaml",
        ":(glob)rule/AI_*_Classical.yaml",
    ]
    specs.extend(f"rule/{rule.file}" for rule in catalog.companion_rulesets)
    if include_process_rules:
        specs.extend(f"rule/{rule.file}" for rule in catalog.process_rulesets)
    specs.append(resolved_distribution.manifest_path)
    specs.extend(("setup/openclash/install.sh", "shell/lib/distribution.sh", "README.md", "docs/openclash-guard.md"))
    return tuple(dict.fromkeys(specs))


def render_distribution_manifest(
    *,
    include_process_rules: bool = False,
    catalog: Catalog | None = None,
    distribution: DistributionCatalog | None = None,
) -> str:
    from .settings import AI_DISTRIBUTION_PATH

    resolved_distribution = distribution or load_distribution(AI_DISTRIBUTION_PATH)
    enabled_channels = tuple(channel for channel in resolved_distribution.channels if channel.enabled)
    artifacts = []
    for path in managed_output_paths(
        include_process_rules=include_process_rules,
        catalog=catalog,
        distribution=resolved_distribution,
    ):
        artifacts.append(
            {
                "path": path,
                "urls": {
                    channel.id: resolved_distribution.url_for(channel.id, path)
                    for channel in enabled_channels
                },
            }
        )
    return json.dumps(
        {
            "schemaVersion": 1,
            "repository": resolved_distribution.repository,
            "ref": resolved_distribution.default_ref,
            "artifacts": artifacts,
        },
        ensure_ascii=False,
        indent=2,
    ) + "\n"


def write_distribution_manifest(
    *,
    include_process_rules: bool = False,
    catalog: Catalog | None = None,
    distribution: DistributionCatalog | None = None,
) -> Path:
    from .settings import AI_DISTRIBUTION_PATH, ROOT

    resolved_distribution = distribution or load_distribution(AI_DISTRIBUTION_PATH)
    path = ROOT / resolved_distribution.manifest_path
    atomic_write_text(
        path,
        render_distribution_manifest(
            include_process_rules=include_process_rules,
            catalog=catalog,
            distribution=resolved_distribution,
        ),
    )
    return path
