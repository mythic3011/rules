#!/usr/bin/env python3
"""Generate the GitHub Service Intake Issue Form from the Region Registry."""
from __future__ import annotations

import json
import sys
from pathlib import Path

_PY_ROOT = Path(__file__).resolve().parent
if str(_PY_ROOT) not in sys.path:
    sys.path.insert(0, str(_PY_ROOT))

import yaml

from ai_profiles.intake_contract import INTAKE_LIMITS, MATCHER_REGISTRY
from ai_profiles.io_utils import atomic_write_text
from ai_profiles.settings import CATALOG_PATHS, ROOT

OUTPUT = ROOT / ".github/ISSUE_TEMPLATE/service_intake.yml"


def build_service_intake_form(options: list[str]) -> dict[str, object]:
    body: list[dict[str, object]] = [
        {
            "type": "markdown",
            "attributes": {
                "value": (
                    "Submit observed facts. You do not need to know the routing implementation.\n"
                    "Generated cfg/rule files are never edited from this form.\n"
                    "If a region is missing, use the Additional / unlisted regions section below.\n"
                )
            },
        },
        {
            "type": "input",
            "id": "service_name",
            "attributes": {"label": "Service name", "placeholder": "Example AI"},
            "validations": {"required": True},
        },
        {
            "type": "input",
            "id": "service_id",
            "attributes": {
                "label": "Service ID (optional)",
                "description": "Lowercase slug. Leave blank to derive it from the service name.",
            },
        },
        {
            "type": "dropdown",
            "id": "matcher_type",
            "attributes": {"label": "Matcher type", "options": list(MATCHER_REGISTRY)},
            "validations": {"required": True},
        },
        {
            "type": "textarea",
            "id": "matcher_values",
            "attributes": {
                "label": "Matcher values",
                "description": "One value per line. Do not include matcher prefixes.",
                "placeholder": "example.com\napi.example.com\n",
            },
            "validations": {"required": True},
        },
        {
            "type": "dropdown",
            "id": "working_regions",
            "attributes": {
                "label": "Confirmed working regions",
                "multiple": True,
                "options": options,
            },
            "validations": {"required": True},
        },
        {
            "type": "dropdown",
            "id": "blocked_regions",
            "attributes": {
                "label": "Confirmed blocked regions",
                "multiple": True,
                "options": options,
            },
        },
        {
            "type": "checkboxes",
            "id": "add_unlisted_regions",
            "attributes": {
                "label": "Other / new region",
                "description": "Tick this if one or more relevant regions are not listed above, then fill the slots below.",
                "options": [{"label": "I need to add one or more unlisted regions."}],
            },
        },
        {
            "type": "markdown",
            "attributes": {
                "value": (
                    "### Additional / unlisted regions\n"
                    f"You can add up to {INTAKE_LIMITS.additional_regions} regions in the same ticket. "
                    "The canonical region ID, flag, group name and regex are generated automatically.\n"
                    "Use the code field for short codes such as `IS`; do not repeat two-letter codes as loose node keywords."
                )
            },
        },
    ]

    for slot in range(1, INTAKE_LIMITS.additional_regions + 1):
        prefix = f"Additional region {slot}"
        body.extend(
            [
                {
                    "type": "dropdown",
                    "id": f"additional_region_{slot}_status",
                    "attributes": {
                        "label": f"{prefix} status",
                        "options": ["Not used", "Works", "Blocked"],
                    },
                },
                {
                    "type": "input",
                    "id": f"additional_region_{slot}_code",
                    "attributes": {
                        "label": f"{prefix} code",
                        "description": "2-3 letter country/region code. The canonical ID is derived from this value.",
                        "placeholder": "IS",
                    },
                },
                {
                    "type": "input",
                    "id": f"additional_region_{slot}_name",
                    "attributes": {"label": f"{prefix} name", "placeholder": "Iceland"},
                },
                {
                    "type": "textarea",
                    "id": f"additional_region_{slot}_aliases",
                    "attributes": {
                        "label": f"{prefix} aliases",
                        "description": "Optional human names, one per line. The primary name is added automatically.",
                        "placeholder": "Ísland\n",
                    },
                },
                {
                    "type": "textarea",
                    "id": f"additional_region_{slot}_keywords",
                    "attributes": {
                        "label": f"{prefix} node keywords",
                        "description": "Optional provider-node city/airport/emoji terms, one per line.",
                        "placeholder": "Reykjavik\nKEF\n🇮🇸\n",
                    },
                },
                {
                    "type": "dropdown",
                    "id": f"additional_region_{slot}_routable",
                    "attributes": {
                        "label": f"{prefix} routing exit",
                        "description": "Yes means provider nodes from this newly created region may be selected as exits.",
                        "options": ["No — observation only", "Yes — add as routing exit"],
                    },
                },
            ]
        )

    body.append(
        {
            "type": "checkboxes",
            "id": "confirmation",
            "attributes": {
                "label": "Confirmation",
                "options": [
                    {
                        "label": "I am reporting observed service reachability, not requesting arbitrary code execution.",
                        "required": True,
                    }
                ],
            },
        }
    )

    return {
        "name": "🌍 Regional service intake",
        "description": "Report service matchers and observed regional availability; automation proposes the registry change.",
        "title": "[Service Intake]: ",
        "labels": ["service-intake"],
        "body": body,
    }


def main() -> None:
    doc = json.loads(CATALOG_PATHS.resolve("regions").read_text(encoding="utf-8"))
    options = [f"{r['id']} — {r.get('name', r['id'])}" for r in doc["regions"]]
    rendered = (
        "# GENERATED by internal/python/generate_service_intake_form.py. Do not edit by hand.\n"
        + yaml.safe_dump(
            build_service_intake_form(options),
            sort_keys=False,
            allow_unicode=True,
            default_flow_style=False,
            width=1000,
        )
    )
    atomic_write_text(OUTPUT, rendered, mode=0o644)


if __name__ == "__main__":
    main()
