from __future__ import annotations

from pathlib import Path

import yaml

from .static_rules import (
    MANAGED_TAILSCALE_DOMAIN_MARKER, MANAGED_TAILSCALE_IP_MARKER, TAILSCALE_DOMAIN_ENTRIES,
)
from .settings import RULE_DIR
from .writer import write_text


_YAML_LOADER = getattr(yaml, "CSafeLoader", yaml.SafeLoader)


def _parsed_payload_entries(text: str) -> set[str]:
    parsed = yaml.load(text, Loader=_YAML_LOADER)
    if isinstance(parsed, dict) and isinstance(parsed.get("payload"), list):
        return {str(item) for item in parsed["payload"]}
    return set(text.splitlines())


def append_domain_entries(path: Path, marker: str, comment_lines: list[str], entries: list[str]) -> None:
    text = path.read_text(encoding="utf-8")
    has_marker = marker in text.splitlines()
    existing_entries = _parsed_payload_entries(text)
    missing_entries = [entry for entry in entries if entry not in existing_entries]
    if not missing_entries and has_marker:
        return

    lines = text.rstrip().splitlines()
    if not has_marker:
        lines.extend(["", marker, *comment_lines])
    for entry in missing_entries:
        lines.append(f"  - '{entry}'")
    write_text(path, "\n".join(lines))


def append_comment_block(path: Path, marker: str, comment_lines: list[str]) -> None:
    text = path.read_text(encoding="utf-8")
    if marker in text.splitlines():
        return
    lines = text.rstrip().splitlines()
    lines.extend(["", marker, *comment_lines])
    write_text(path, "\n".join(lines))

def migrate_custom_direct_supporting_rules() -> None:
    custom_direct_domain = RULE_DIR / "Custom_Direct_Domain.yaml"
    append_domain_entries(
        custom_direct_domain,
        MANAGED_TAILSCALE_DOMAIN_MARKER,
        [
            "# Tailscale control-plane domains should route DIRECT.",
            "# fake-ip-filter only affects DNS handling. It does not force DIRECT routing.",
            "# Tailscale exit-node traffic still needs firewall-level TProxy bypass",
            "# for the tailscale interface on router deployments.",
        ],
        TAILSCALE_DOMAIN_ENTRIES,
    )

    custom_direct_classical_ip = RULE_DIR / "Custom_Direct_Classical_IP.yaml"
    append_comment_block(
        custom_direct_classical_ip,
        MANAGED_TAILSCALE_IP_MARKER,
        [
            "# Tailscale IP ranges and DERP relay destinations change over time.",
            "# Do not hardcode Tailscale CIDR ranges without a dated verification step.",
            "# Prefer domain DIRECT rules plus firewall-level TProxy bypass for the tailscale interface.",
            "# Verify current official Tailscale firewall guidance before adding static IP-CIDR rules.",
        ],
    )


