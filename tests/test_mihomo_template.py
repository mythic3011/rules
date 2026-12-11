from __future__ import annotations

import hashlib
import ipaddress
import os
import re
import unittest
from pathlib import Path

import yaml

from ai_profiles_test_support import load_generator
from ai_profiles.catalog import load_catalog
from ai_profiles.intake import RegionProposal, _merge_region_metadata, _validate_display_text
from ai_profiles.intake_contract import parse_matcher_values
from ai_profiles.profile_languages import _is_yaml_comment
from ai_profiles.profile_spec import _negative_filter
from ai_profiles.profile_templates import load_profile_template_registry
from ai_profiles.render.template import load_template, render_template
from ai_profiles.settings import TEMPLATE_DIR
from ai_profiles.upstream_hosts import resolve_domain_lists
from ai_profiles.validation import _host_matches_suffix


MODULE = load_generator("generate_ai_profiles_template")


class MihomoTemplateTest(unittest.TestCase):
    def test_all_published_yaml_templates_have_safe_controller_and_tls_defaults(self) -> None:
        root = Path(__file__).resolve().parents[1]
        for template in load_profile_template_registry().for_format("yaml"):
            with self.subTest(template=template.id):
                profile = yaml.safe_load((root / template.path).read_text())
                host, _ = profile["external-controller"].rsplit(":", 1)
                self.assertTrue(ipaddress.ip_address(host).is_loopback)
                for provider in profile["proxy-providers"].values():
                    self.assertNotIn("skip-cert-verify", provider.get("override", {}))

    def test_security_defaults_isolate_controller_and_preserve_node_tls_settings(self) -> None:
        for strict in (False, True):
            for language in (None, "en", "zh-Hant", "zh-Hans"):
                with self.subTest(strict=strict, language=language):
                    profile = yaml.safe_load(MODULE.render_yaml(strict=strict, language=language))
                    host, port = profile["external-controller"].rsplit(":", 1)
                    self.assertTrue(ipaddress.ip_address(host).is_loopback)
                    self.assertTrue(port.isdecimal())
                    # Controller exposure is separate from the intentional LAN proxy listeners.
                    self.assertTrue(profile["allow-lan"])
                    self.assertEqual(profile["bind-address"], "*")
                    for provider in profile["proxy-providers"].values():
                        self.assertNotIn("skip-cert-verify", provider.get("override", {}))

    def test_template_declares_only_renderer_owned_slots(self) -> None:
        template = load_template(TEMPLATE_DIR / "Custom_Clash_AI.yaml.tpl")
        expected = {
            "TITLE",
            "PROFILE_MARKER",
            "PROFILE_DESCRIPTION",
            "PROFILE_POLICY_NOTES",
            "GENERATOR_NOTE",
            "PORTS_SECTION",
            "PROXY_PROVIDERS_SECTION",
            "GEODATA_SECTION",
            "LOGGING_SECTION",
            "PROFILE_SECTION",
            "TUN_SECTION",
            "PROXY_GROUPS_SECTION",
            "RULES_SECTION",
            "RULE_PROVIDERS_SECTION",
            "PROVIDER_NOISE_EXCLUDE_PATTERN",
            "SECRET_LINES",
            "DNS_CONFIG",
            "PROXY_GROUPS",
            "RULES",
            "RULE_PROVIDERS",
        }
        actual = {
            token.split("}}", 1)[0]
            for token in template.split("{{")[1:]
        }
        self.assertEqual(actual, expected)

    def test_render_template_rejects_contract_mismatch(self) -> None:
        with self.assertRaisesRegex(RuntimeError, "missing=.*VALUE"):
            render_template("before {{VALUE}} after", {})
        with self.assertRaisesRegex(RuntimeError, "unexpected=.*EXTRA"):
            render_template("before {{VALUE}} after", {"VALUE": "ok", "EXTRA": "no"})

    def test_rendered_profiles_have_no_template_placeholders(self) -> None:
        for strict in (False, True):
            rendered = MODULE.render_yaml(strict=strict)
            self.assertNotIn("{{", rendered)
            self.assertNotIn("}}", rendered)
            for service in load_catalog().services:
                if "mihomo" in service.projections:
                    self.assertIn(f'name: "{service.group}"', rendered)
            self.assertIn('"jules.googleapis.com":', rendered)

    def test_explicit_language_changes_yaml_comments_only(self) -> None:
        for strict in (False, True):
            rendered = {
                language: MODULE.render_yaml(strict=strict, language=language)
                for language in ("en", "zh-Hant", "zh-Hans")
            }
            parsed = [yaml.safe_load(text) for text in rendered.values()]
            self.assertTrue(all(profile == parsed[0] for profile in parsed[1:]))
            comments = {
                language: "\n".join(
                    line for line in text.splitlines() if line.lstrip().startswith("#")
                )
                for language, text in rendered.items()
            }
            self.assertEqual(len(set(comments.values())), 3)
            for language, text in rendered.items():
                self.assertIn(
                    {"en": "# Generated by Profile Builder.", "zh-Hant": "# 由 Profile Builder 產生。", "zh-Hans": "# 由 Profile Builder 生成。"}[language],
                    text,
                )
                self.assertNotRegex(comments[language], r"https?://|(?:token|password|credential)\s*[:=]")
                self.assertNotIn("Custom_OpenClash_Rules", comments[language])

    def test_default_yaml_bytes_are_stable_and_language_is_validated(self) -> None:
        if not os.environ.get("OPENCLASH_SECRET", "").strip():
            self.assertEqual(
                hashlib.sha256(MODULE.render_yaml(strict=False).encode()).hexdigest(),
                "66260618e5915d2ec9ede6ac920331cdb6f13f5e332a93f77f7aa47b6d902049",
            )
            self.assertEqual(
                hashlib.sha256(MODULE.render_yaml(strict=True).encode()).hexdigest(),
                "d177832286da0af88ded48a2e69654148b377b8484d04a2c71f825f5d19cd05d",
            )
        with self.assertRaisesRegex(ValueError, "Unsupported profile language"):
            MODULE.render_yaml(strict=False, language="fr")

    def test_comment_catalog_rejects_unicode_line_breaks_and_c1_controls(self) -> None:
        for unsafe in ("# first\u0085second", "# first\u2028second", "# first\u2029second", "# bad\u0085"):
            self.assertFalse(_is_yaml_comment(unsafe))

    def test_manual_group_excludes_hk_and_matches_us_in_parsed_yaml(self) -> None:
        for strict in (False, True):
            profile = yaml.safe_load(MODULE.render_yaml(strict=strict))
            manual = next(g for g in profile["proxy-groups"] if g["name"] == "🚀 手動選擇")
            pattern = manual["filter"]
            self.assertNotIn("\x08", pattern)
            self.assertIn(r"\bHKG\b", pattern)
            self.assertIsNone(re.search(pattern, "HKG-01"))
            self.assertIsNone(re.search(pattern, "HK-01"))
            self.assertIsNotNone(re.search(pattern, "US-01"))

    def test_combine_filter_unanchored_matches_region_node_names(self) -> None:
        pattern = _negative_filter(r"(?i)(?:🇰🇷|\bKR\b)", (r"\bHK\b",))
        self.assertIsNotNone(pattern)
        assert pattern is not None
        self.assertIsNotNone(re.search(pattern, "🇰🇷 KR-01 Seoul"))
        self.assertIsNone(re.search(pattern, "🇰🇷 HK-01"))

    def test_intake_and_validation_security_boundaries(self) -> None:
        for bad_cidr in ("0.0.0.0/0", "10.0.0.0/8", "2000::/3"):
            with self.subTest(cidr=bad_cidr):
                with self.assertRaises(ValueError):
                    parse_matcher_values("IP-CIDR", bad_cidr)
        with self.assertRaises(ValueError):
            _validate_display_text("Bad`Name", field="Service name")
        with self.assertRaises(ValueError):
            _validate_display_text("Bad\nName", field="Service name")

        record: dict[str, object] = {
            "id": "kr",
            "countryCodes": ["KR"],
            "aliases": [],
            "keywords": [],
            "terms": r"\bKR\b",
        }
        changed = _merge_region_metadata(
            record,
            RegionProposal(
                slot=1,
                name="KR",
                code="KR",
                status="works",
                routable=True,
                aliases=("South Korea",),
                keywords=(),
            ),
        )
        self.assertTrue(changed)
        self.assertEqual(record["aliases"], ["KR", "South Korea"])
        self.assertNotIn("|KR", str(record["terms"]))

        self.assertFalse(_host_matches_suffix("evilgoogle.com", "google.com"))
        self.assertTrue(_host_matches_suffix("api.google.com", "google.com"))

    def test_upstream_hosts_rejects_space_separated_attributed_include(self) -> None:
        with self.assertRaisesRegex(RuntimeError, "Attributed upstream include"):
            resolve_domain_lists(
                base_url="https://example.com",
                root_lists=("root",),
                fetch_text=lambda _url: "include:other @cn\n",
            )


if __name__ == "__main__":
    unittest.main()
