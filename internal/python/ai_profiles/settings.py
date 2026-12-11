from __future__ import annotations

import os
from pathlib import Path
from typing import TYPE_CHECKING

from .paths import CatalogPaths

if TYPE_CHECKING:
    from .distribution import DistributionCatalog

ROOT = Path(__file__).resolve().parents[3]

RULE_DIR = ROOT / "rule"

CFG_DIR = ROOT / "cfg"

YAML_DIR = CFG_DIR / "yaml"

DOCS_DIR = ROOT / "docs"

DATA_DIR = ROOT / "internal" / "config"

AI_CATALOG_DIR = DATA_DIR / "ai-routing"
CATALOG_PATHS = CatalogPaths(AI_CATALOG_DIR)
AI_CORE_DIR = AI_CATALOG_DIR / "core"
AI_PROJECTIONS_DIR = AI_CATALOG_DIR / "projections"
AI_CATALOGS_DIR = AI_CATALOG_DIR / "catalogs"
AI_SOURCES_DIR = AI_CATALOG_DIR / "sources"

AI_DISTRIBUTION_PATH = CATALOG_PATHS.resolve("distribution")

TEMPLATE_DIR = ROOT / "internal" / "templates" / "ai-routing"

INI_MVP_PLAN_PATH = ROOT / "internal" / "generated" / "ai-routing" / "hk.ini-mvp-plan.json"


def _distribution() -> DistributionCatalog:
    from .distribution import load_distribution

    return load_distribution(AI_DISTRIBUTION_PATH)


def openclash_secret() -> str:
    return os.environ.get("OPENCLASH_SECRET", "").strip()


def process_rules_enabled() -> bool:
    return os.getenv("ENABLE_PROCESS_RULES", "false").lower() == "true"


def repo_slug() -> str:
    return _distribution().repository


def repo_url() -> str:
    return f"https://github.com/{repo_slug()}"


def base_url() -> str:
    return _distribution().base_url("rolling")


def __getattr__(name: str) -> object:
    if name == "REPO_SLUG":
        return repo_slug()
    if name == "REPO_URL":
        return repo_url()
    if name == "BASE_URL":
        return base_url()
    if name == "OPENCLASH_SECRET":
        return openclash_secret()
    if name == "ENABLE_PROCESS_RULES":
        return process_rules_enabled()
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")
