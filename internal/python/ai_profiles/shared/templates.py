"""Shared IO + template abstraction for generators.

Centralizes reading config JSON and text/`string.Template` files so generators
compose from external presentation/config rather than hardcoding strings. Uses
only the standard library (no Jinja2).
"""
from __future__ import annotations

import json
from pathlib import Path
from string import Template
from typing import Any

_REPOSITORY_ROOT = Path(__file__).resolve().parents[4]
_TEXT_CACHE: dict[Path, tuple[int, int, str]] = {}
_TEMPLATE_CACHE: dict[Path, tuple[int, int, Template]] = {}


def clear_template_caches() -> None:
    _TEXT_CACHE.clear()
    _TEMPLATE_CACHE.clear()


def _resolve_path(path: str | Path) -> Path:
    return (_REPOSITORY_ROOT / path).resolve()


def load_text(path: str | Path) -> str:
    resolved = _resolve_path(path)
    stat = resolved.stat()
    cached = _TEXT_CACHE.get(resolved)
    if cached is not None and cached[0] == stat.st_mtime_ns and cached[1] == stat.st_size:
        return cached[2]
    text = resolved.read_text(encoding="utf-8")
    _TEXT_CACHE[resolved] = (stat.st_mtime_ns, stat.st_size, text)
    return text


def load_json(path: str | Path) -> dict[str, Any]:
    return json.loads(load_text(path))


def load_template(path: str | Path) -> Template:
    resolved = _resolve_path(path)
    stat = resolved.stat()
    cached = _TEMPLATE_CACHE.get(resolved)
    if cached is not None and cached[0] == stat.st_mtime_ns and cached[1] == stat.st_size:
        return cached[2]
    template = Template(load_text(resolved))
    _TEMPLATE_CACHE[resolved] = (stat.st_mtime_ns, stat.st_size, template)
    return template


def render_template(path: str | Path, context: dict[str, object]) -> str:
    return load_template(path).substitute(
        {key: str(value) for key, value in context.items()}
    )
