from __future__ import annotations

import re
from pathlib import Path
from typing import Mapping

_PLACEHOLDER_RE = re.compile(r"\{\{([A-Z][A-Z0-9_]*)\}\}")
_TEMPLATE_CACHE: dict[Path, tuple[tuple[int, int], str]] = {}


def load_template(path: Path) -> str:
    resolved = path.resolve()
    try:
        stat = resolved.stat()
        key = (stat.st_mtime_ns, stat.st_size)
        cached = _TEMPLATE_CACHE.get(resolved)
        if cached is not None and cached[0] == key:
            return cached[1]
        content = resolved.read_text(encoding="utf-8").rstrip("\n")
        _TEMPLATE_CACHE[resolved] = (key, content)
        return content
    except OSError as exc:
        raise RuntimeError(f"Template is unavailable: {path}") from exc


def render_template(template: str, values: Mapping[str, str]) -> str:
    placeholders = set(_PLACEHOLDER_RE.findall(template))
    supplied = set(values)
    missing = placeholders - supplied
    unexpected = supplied - placeholders
    if missing or unexpected:
        details: list[str] = []
        if missing:
            details.append(f"missing={sorted(missing)}")
        if unexpected:
            details.append(f"unexpected={sorted(unexpected)}")
        raise RuntimeError("Template values do not match placeholders: " + ", ".join(details))

    return _PLACEHOLDER_RE.sub(lambda match: values[match.group(1)], template)
