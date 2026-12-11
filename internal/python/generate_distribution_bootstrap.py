#!/usr/bin/env python3
"""Embed canonical distribution sources into the public bootstrap installer."""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

_PY_ROOT = Path(__file__).resolve().parent
if str(_PY_ROOT) not in sys.path:
    sys.path.insert(0, str(_PY_ROOT))

from ai_profiles.distribution import load_distribution
from ai_profiles.io_utils import atomic_write_text, load_release_signing_config

ROOT = Path(__file__).resolve().parents[2]
CATALOG = ROOT / "internal" / "config" / "ai-routing" / "catalogs" / "distribution.json"
INSTALLER = ROOT / "setup" / "openclash" / "install.sh"
SHELL_CATALOG = ROOT / "shell" / "lib" / "distribution.sh"
SHELL_MANIFEST = ROOT / "shell" / "manifest.json"
BEGIN = "# BEGIN GENERATED DISTRIBUTION SOURCES"
END = "# END GENERATED DISTRIBUTION SOURCES"
SHELL_BEGIN = "# BEGIN GENERATED DISTRIBUTION CATALOG"
SHELL_END = "# END GENERATED DISTRIBUTION CATALOG"
README = ROOT / "README.md"
README_BEGIN = "<!-- BEGIN GENERATED OPENCLASH GUARD QUICK START -->"
README_END = "<!-- END GENERATED OPENCLASH GUARD QUICK START -->"
GUARD_DOC = ROOT / "docs" / "openclash-guard.md"
DOC_BEGIN = "<!-- BEGIN GENERATED OPENCLASH GUARD INSTALL -->"
DOC_END = "<!-- END GENERATED OPENCLASH GUARD INSTALL -->"

_SAFE_SHELL_VALUE_RE = re.compile(r"^[A-Za-z0-9._:/@+-]+$")


def _safe_shell_assign(variable: str, value: str) -> str:
    if not _SAFE_SHELL_VALUE_RE.fullmatch(value):
        raise ValueError(f"Unsafe shell scalar for {variable}: {value!r}")
    return f"{variable}='{value}'"


def replace_block(path: Path, begin: str, end: str, lines: list[str], *, mode: int | None = None) -> None:
    text = path.read_text(encoding="utf-8")
    if text.count(begin) != 1 or text.count(end) != 1:
        raise ValueError(f"Expected unique markers in {path}: {begin!r} / {end!r}")
    start = text.index(begin)
    finish = text.index(end, start) + len(end)
    updated = text[:start] + "\n".join(lines) + text[finish:]
    file_mode = mode if mode is not None else (path.stat().st_mode & 0o777)
    atomic_write_text(path, updated, mode=file_mode)


def main() -> None:
    document = load_distribution(CATALOG)
    sources = {item.id: item for item in document.channels}
    shell_manifest = json.loads(SHELL_MANIFEST.read_text(encoding="utf-8"))
    guard_app = shell_manifest["apps"]["openclash-guard"]
    artifact = guard_app["output"]
    artifact_manifest = guard_app["manifest"]
    artifact_checksum = guard_app["checksum"]
    runtime_policy = document.artifact("runtime-policy").path
    runtime_templates = document.artifact("runtime-templates").path
    signing = load_release_signing_config(ROOT / "internal/config/release-signing.json")
    signature_path = document.artifact("guard-signature").path
    if not re.fullmatch(r"dist/[A-Za-z0-9._-]+", signature_path):
        raise ValueError("Invalid signing projection")
    key = signing["publicKey"].rstrip()

    lines = [BEGIN]
    for source_id, variable in (("cdn", "SOURCE_CDN_BASE"), ("raw", "SOURCE_GITHUB_RAW_BASE")):
        base = document.base_url(source_id)
        lines.append(_safe_shell_assign(variable, base))
    lines.extend([
        _safe_shell_assign("SOURCE_GUARD_PATH", artifact),
        _safe_shell_assign("SOURCE_GUARD_MANIFEST", artifact_manifest),
        _safe_shell_assign("SOURCE_GUARD_CHECKSUM", artifact_checksum),
        _safe_shell_assign("SOURCE_GUARD_SIGNATURE", signature_path),
        f"SOURCE_GUARD_PUBLIC_KEY='{key}'",
        END,
    ])
    replace_block(INSTALLER, BEGIN, END, lines)

    shell_lines = [SHELL_BEGIN]
    for source_id, variable in (("raw", "_GUARD_DISTRIBUTION_RAW_BASE"), ("cdn", "_GUARD_DISTRIBUTION_CDN_BASE")):
        base = document.base_url(source_id)
        shell_lines.append(_safe_shell_assign(variable, base))
    shell_lines.extend(
        (
            _safe_shell_assign("_GUARD_DISTRIBUTION_ARTIFACT", artifact),
            _safe_shell_assign("_GUARD_DISTRIBUTION_MANIFEST", artifact_manifest),
            _safe_shell_assign("_GUARD_DISTRIBUTION_CHECKSUM", artifact_checksum),
            _safe_shell_assign("_GUARD_DISTRIBUTION_POLICY", runtime_policy),
            _safe_shell_assign("_GUARD_DISTRIBUTION_TEMPLATES", runtime_templates),
            _safe_shell_assign("_GUARD_DISTRIBUTION_SIGNATURE", signature_path),
            f"_GUARD_DISTRIBUTION_PUBLIC_KEY='{key}'",
            SHELL_END,
        )
    )
    replace_block(SHELL_CATALOG, SHELL_BEGIN, SHELL_END, shell_lines)

    alias = document.bootstrap_alias
    raw_url = document.url_for("raw", artifact)
    cdn_url = document.url_for("cdn", artifact)
    replace_block(
        README,
        README_BEGIN,
        README_END,
        [
            README_BEGIN,
            "```sh",
            f"curl -fsSL {alias} | sh",
            "```",
            "",
            "Opens the interactive OpenClash Guard menu, auto-detects the router environment, and guides first-time setup. See the [OpenClash Guard guide](docs/openclash-guard.md) for direct-source fallback and headless use.",
            README_END,
        ],
    )
    replace_block(
        GUARD_DOC,
        DOC_BEGIN,
        DOC_END,
        [
            DOC_BEGIN,
            "Use the stable human-facing bootstrap alias:",
            "",
            "```sh",
            f"curl -fsSL {alias} | sh",
            "```",
            "",
            "With no arguments and a controlling terminal, the generated guard opens its interactive menu and reads input from `/dev/tty`. The alias is only an onboarding redirect; runtime refresh does not depend on it.",
            "",
            "### Direct Sources / Fallback",
            "",
            "Raw GitHub and CDN commands are generated from the canonical distribution catalog:",
            "",
            "```sh",
            f"curl -fsSL {raw_url} | sh",
            f"curl -fsSL {cdn_url} | sh",
            "```",
            "",
            "For a one-shot headless command:",
            "",
            "```sh",
            f"curl -fsSL {alias} | sh -s -- status",
            "```",
            DOC_END,
        ],
    )


if __name__ == "__main__":
    main()
