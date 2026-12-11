from __future__ import annotations

import unittest
from pathlib import Path

import yaml

from ai_profiles.catalog import load_catalog
from ai_profiles.settings import CFG_DIR, ROOT, RULE_DIR
from validate_generated_profiles import ValidationError, validate_service_groups


RELAXED_YAML = CFG_DIR / "yaml" / "Custom_Clash_AI.yaml"
STRICT_YAML = CFG_DIR / "yaml" / "Custom_Clash_AI_Strict.yaml"
INI_PATH = CFG_DIR / "Custom_Clash_AI.ini"
FRAGMENT_YAML = ROOT / "internal" / "generated" / "ai-routing" / "hk.mihomo-fragment.yaml"


def _load_payload(filename: str) -> tuple[str, ...]:
    doc = yaml.safe_load((RULE_DIR / filename).read_text(encoding="utf-8"))
    return tuple(doc.get("payload", ()))


def _matches_classical(entry: str, host: str) -> bool:
    parts = entry.split(",")
    if len(parts) < 2:
        return False
    kind, value = parts[0], parts[1].lower()
    h = host.lower()
    if kind == "DOMAIN":
        return h == value
    if kind == "DOMAIN-SUFFIX":
        return h == value or h.endswith("." + value)
    if kind == "DOMAIN-KEYWORD":
        return value in h
    return False


def _matches_any(payload: tuple[str, ...], host: str) -> bool:
    return any(_matches_classical(entry, host) for entry in payload)


def _transitive_targets(edges: dict[str, list[str]], start: str) -> set[str]:
    visited: set[str] = set()
    stack = list(edges.get(start, ()))
    while stack:
        node = stack.pop()
        if node in visited:
            continue
        visited.add(node)
        if node in edges:
            stack.extend(edges[node])
    return visited


def _evaluate_first_match(
    ordered_rules: list[tuple[str, tuple[str, ...], str]],
    host: str,
    default_target: str = "🐟 漏網之魚",
) -> tuple[str, str]:
    for name, payload, target in ordered_rules:
        if _matches_any(payload, host):
            return name, target
    return "MATCH", default_target


class AiRoutingEfficiencyRegressionTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.catalog = load_catalog()
        cls.relaxed = yaml.safe_load(RELAXED_YAML.read_text(encoding="utf-8"))
        cls.strict = yaml.safe_load(STRICT_YAML.read_text(encoding="utf-8"))
        cls.fragment = yaml.safe_load(FRAGMENT_YAML.read_text(encoding="utf-8"))
        cls.ini_text = INI_PATH.read_text(encoding="utf-8")
        cls.ini_rulesets = [
            line for line in cls.ini_text.splitlines() if line.startswith("ruleset=")
        ]

    def test_first_match_no_shadowing_for_pre_ai_downloads_and_telemetry(self) -> None:
        yaml_rules = self.relaxed["rules"]
        pre_ai = [
            "RULE-SET,Claude_Assets_Direct_Classical,🎯 全球直連",
            "RULE-SET,Claude_Telemetry_Classical,⛔ 拒絕",
            "RULE-SET,HuggingFace_Download_Direct_Classical,🎯 全球直連",
            "RULE-SET,Cursor_Download_Direct_Classical,🎯 全球直連",
        ]
        broad_ai = [
            "RULE-SET,AI_Claude_Classical,🔐 Claude Account Guard",
            "GEOSITE,anthropic,🔐 Claude Account Guard",
            "RULE-SET,AI_HuggingFace_Classical,🤗 Hugging Face",
            "RULE-SET,AI_Cursor_Classical,🤖 Cursor",
            "GEOSITE,category-ai-!cn,🤖 AI Other",
        ]
        max_pre_yaml = max(yaml_rules.index(rule) for rule in pre_ai)
        min_ai_yaml = min(yaml_rules.index(rule) for rule in broad_ai)
        self.assertLess(max_pre_yaml, min_ai_yaml)

        def ini_idx(needle: str) -> int:
            for idx, line in enumerate(self.ini_rulesets):
                if needle in line:
                    return idx
            self.fail(f"Missing INI ruleset: {needle}")

        max_pre_ini = max(
            ini_idx(name)
            for name in (
                "Claude_Assets_Direct_Classical.yaml",
                "Claude_Telemetry_Classical.yaml",
                "HuggingFace_Download_Direct_Classical.yaml",
                "Cursor_Download_Direct_Classical.yaml",
            )
        )
        min_ai_ini = min(
            ini_idx(needle)
            for needle in (
                "AI_Claude_Classical.yaml",
                "rules/clash/anthropic.yaml",
                "AI_HuggingFace_Classical.yaml",
                "AI_Cursor_Classical.yaml",
                "rules/clash/all.yaml",
            )
        )
        self.assertLess(max_pre_ini, min_ai_ini)

    def test_no_duplicate_rules_or_double_rejected_anthropic(self) -> None:
        for label, doc in (("relaxed", self.relaxed), ("strict", self.strict)):
            rules = doc["rules"]
            self.assertEqual(len(rules), len(set(rules)), f"Duplicate YAML rules in {label}")
            self.assertFalse(
                any("anthropic" in rule and rule.endswith("⛔ 拒絕") for rule in rules),
                f"Unexpected anthropic reject rule in {label}",
            )
        self.assertEqual(len(self.ini_rulesets), len(set(self.ini_rulesets)))
        anthropic_rejects = [
            line for line in self.ini_rulesets if "anthropic" in line and line.startswith("ruleset=⛔ 拒絕,")
        ]
        self.assertEqual(anthropic_rejects, [])

    def test_shared_infrastructure_does_not_overmatch_claude(self) -> None:
        claude_payload = _load_payload("AI_Claude_Classical.yaml")
        self.assertEqual(len(claude_payload), 12)
        for forbidden_rule in (
            "DOMAIN-SUFFIX,sentry.io",
            "DOMAIN-SUFFIX,statsigapi.net",
            "DOMAIN-SUFFIX,intercom.io",
            "DOMAIN-SUFFIX,intercomcdn.com",
            "DOMAIN,cdn.usefathom.com",
            "DOMAIN-KEYWORD,datadog",
            "DOMAIN-KEYWORD,sentry",
            "DOMAIN-KEYWORD,sift",
            "DOMAIN,storage.googleapis.com",
            "DOMAIN-SUFFIX,auth0.com",
            "DOMAIN-SUFFIX,stripe.com",
            "IP-ASN,14061",
        ):
            self.assertNotIn(forbidden_rule, claude_payload)

        for unrelated_host in (
            "app.sentry.io",
            "o999999.ingest.sentry.io",
            "api.datadoghq.com",
            "widget.intercom.io",
            "js.intercomcdn.com",
            "events.statsigapi.net",
            "cdn.sift.com",
            "cdn.usefathom.com",
            "storage.googleapis.com",
            "other-tenant.auth0.com",
            "api.stripe.com",
            "time.apple.com",
            "time.windows.com",
        ):
            self.assertFalse(
                _matches_any(claude_payload, unrelated_host),
                f"Unrelated shared-infra host matched AI_Claude_Classical: {unrelated_host}",
            )
        self.assertNotIn("category-ntp", "\n".join(self.relaxed["rules"]))
        self.assertNotIn("category-ntp", "\n".join(self.strict["rules"]))
        self.assertNotIn("category-ntp", self.ini_text)

    def test_download_and_telemetry_exceptions_never_capture_auth_or_core_apis(self) -> None:
        exception_payloads = {
            name: _load_payload(name)
            for name in (
                "Claude_Assets_Direct_Classical.yaml",
                "Claude_Telemetry_Classical.yaml",
                "HuggingFace_Download_Direct_Classical.yaml",
                "Cursor_Download_Direct_Classical.yaml",
            )
        }
        protected_auth_and_api_hosts = (
            "anthropic.com",
            "api.anthropic.com",
            "console.anthropic.com",
            "claude.ai",
            "api.claude.ai",
            "claude.com",
            "anthropic.auth0.com",
            "api.openai.com",
            "auth0.openai.com",
            "chatgpt.com",
            "huggingface.co",
            "api-inference.huggingface.co",
            "cursor.sh",
            "api2.cursor.sh",
            "api.cursorapi.com",
        )
        for ruleset_name, payload in exception_payloads.items():
            for host in protected_auth_and_api_hosts:
                self.assertFalse(
                    _matches_any(payload, host),
                    f"{ruleset_name} captured core auth/API host {host}",
                )

    def test_protected_and_fail_closed_groups_cannot_transitively_reach_direct(self) -> None:
        direct_names = {"DIRECT", self.catalog.group("direct")}

        # YAML relaxed + strict
        for label, doc, fail_closed_groups in (
            (
                "relaxed",
                self.relaxed,
                ("🔐 Claude Account Guard", "🤖 ChatGPT", "🤖 Google AI", "🤖 Poe", "🎵 Flow Music", "🛡️ DNS Proxy"),
            ),
            (
                "strict",
                self.strict,
                tuple(
                    group["name"]
                    for group in self.strict["proxy-groups"]
                    if group["name"] != self.catalog.group("direct")
                ),
            ),
        ):
            edges = {
                group["name"]: list(group.get("proxies") or ())
                for group in doc["proxy-groups"]
            }
            for group_name in fail_closed_groups:
                reachable = _transitive_targets(edges, group_name)
                self.assertFalse(
                    reachable & direct_names,
                    f"{label} group {group_name} transitively reaches DIRECT via {reachable & direct_names}",
                )

        # Fragment (TS Mihomo compiler output)
        frag_edges = {
            group["name"]: list(group.get("proxies") or ())
            for group in self.fragment["proxy-groups"]
        }
        for group_name in ("🔐 Claude Account Guard", "🤖 ChatGPT", "🤖 Poe", "🎵 Flow Music", "🌊 Windsurf", "🤗 Hugging Face"):
            self.assertFalse(_transitive_targets(frag_edges, group_name) & direct_names)

        # INI
        ini_edges: dict[str, list[str]] = {}
        for line in self.ini_text.splitlines():
            if line.startswith("custom_proxy_group="):
                parts = line.split("`")
                name = parts[0].removeprefix("custom_proxy_group=")
                ini_edges[name] = [field[2:] for field in parts[2:] if field.startswith("[]")]
        for group_name in ("🔐 Claude Account Guard", "🤖 ChatGPT", "🤖 Google AI", "🤖 Poe", "🎵 Flow Music", "🌊 Windsurf", "🤗 Hugging Face"):
            self.assertFalse(_transitive_targets(ini_edges, group_name) & direct_names)

        # Validator rejects a synthetic nested DIRECT leak through a manual selector
        poisoned = [dict(group, proxies=list(group.get("proxies") or ())) for group in self.relaxed["proxy-groups"]]
        chatgpt = next(group for group in poisoned if group["name"] == "🤖 ChatGPT")
        chatgpt["proxies"].insert(0, self.catalog.group("manual"))
        with self.assertRaisesRegex(ValidationError, "transitively reach DIRECT"):
            validate_service_groups(poisoned, strict=False, catalog=self.catalog)

    def test_yaml_and_ini_policy_consistency_for_pre_ai_and_claude(self) -> None:
        for provider_key, expected_target in (
            ("Claude_Assets_Direct_Classical", "🎯 全球直連"),
            ("Claude_Telemetry_Classical", "⛔ 拒絕"),
            ("HuggingFace_Download_Direct_Classical", "🎯 全球直連"),
            ("Cursor_Download_Direct_Classical", "🎯 全球直連"),
            ("AI_Claude_Classical", "🔐 Claude Account Guard"),
        ):
            self.assertIn(f"RULE-SET,{provider_key},{expected_target}", self.relaxed["rules"])
            self.assertTrue(
                any(
                    line.startswith(f"ruleset={expected_target},") and f"{provider_key}.yaml" in line
                    for line in self.ini_rulesets
                ),
                f"INI target mismatch for {provider_key}",
            )

    def test_traffic_replay_offloads_bulk_downloads_and_stops_overmatching(self) -> None:
        legacy_claude = (
            "DOMAIN-SUFFIX,anthropic.com",
            "DOMAIN-SUFFIX,claude.ai",
            "DOMAIN-SUFFIX,claude.com",
            "DOMAIN-SUFFIX,clau.de",
            "DOMAIN-SUFFIX,claudemcpclient.com",
            "DOMAIN-SUFFIX,claudemcpcontent.com",
            "DOMAIN-SUFFIX,claudeusercontent.com",
            "DOMAIN-SUFFIX,sentry.io",
            "DOMAIN-SUFFIX,statsigapi.net",
            "DOMAIN-SUFFIX,intercom.io",
            "DOMAIN-SUFFIX,intercomcdn.com",
            "DOMAIN,servd-anthropic-website.b-cdn.net",
            "DOMAIN,anthropic.com.cdn.cloudflare.net",
            "DOMAIN,anthropic.auth0.com",
            "DOMAIN,anthropic-com.ghost.io",
            "DOMAIN,browser-intake-us5-datadoghq.com",
            "DOMAIN,cdn.usefathom.com",
            "DOMAIN-KEYWORD,datadog",
            "DOMAIN-KEYWORD,sentry",
            "DOMAIN-KEYWORD,sift",
        )
        before_chain = [
            ("AI_Claude_Classical(legacy)", legacy_claude, "🔐 Claude Account Guard"),
            ("AI_HuggingFace_Classical", _load_payload("AI_HuggingFace_Classical.yaml"), "🤗 Hugging Face"),
            ("AI_Cursor_Classical", _load_payload("AI_Cursor_Classical.yaml"), "🤖 Cursor"),
            ("HuggingFace_Download_Direct_Classical", _load_payload("HuggingFace_Download_Direct_Classical.yaml"), "🎯 全球直連"),
            ("Cursor_Download_Direct_Classical", _load_payload("Cursor_Download_Direct_Classical.yaml"), "🎯 全球直連"),
        ]
        after_chain = [
            ("Claude_Assets_Direct_Classical", _load_payload("Claude_Assets_Direct_Classical.yaml"), "🎯 全球直連"),
            ("Claude_Telemetry_Classical", _load_payload("Claude_Telemetry_Classical.yaml"), "⛔ 拒絕"),
            ("HuggingFace_Download_Direct_Classical", _load_payload("HuggingFace_Download_Direct_Classical.yaml"), "🎯 全球直連"),
            ("Cursor_Download_Direct_Classical", _load_payload("Cursor_Download_Direct_Classical.yaml"), "🎯 全球直連"),
            ("AI_Claude_Classical", _load_payload("AI_Claude_Classical.yaml"), "🔐 Claude Account Guard"),
            ("AI_HuggingFace_Classical", _load_payload("AI_HuggingFace_Classical.yaml"), "🤗 Hugging Face"),
            ("AI_Cursor_Classical", _load_payload("AI_Cursor_Classical.yaml"), "🤖 Cursor"),
        ]

        # Representative traffic sample (MB over 90 days; downloads.claude.ai from audit = 15.49 GB)
        flows = [
            ("downloads.claude.ai", 15490.0),
            ("servd-anthropic-website.b-cdn.net", 250.0),
            ("api.anthropic.com", 1200.0),
            ("claude.ai", 900.0),
            ("anthropic.auth0.com", 15.0),
            ("browser-intake-us5-datadoghq.com", 80.0),
            ("o1158394.ingest.us.sentry.io", 45.0),
            ("app.sentry.io", 120.0),
            ("api.datadoghq.com", 310.0),
            ("widget.intercom.io", 65.0),
            ("cdn-lfs.hf.co", 4200.0),
            ("downloads.cursor-cdn.com", 850.0),
        ]

        before_claude_mb = 0.0
        after_claude_mb = 0.0
        for host, mb in flows:
            _, before_target = _evaluate_first_match(before_chain, host)
            _, after_target = _evaluate_first_match(after_chain, host)
            if before_target == "🔐 Claude Account Guard":
                before_claude_mb += mb
            if after_target == "🔐 Claude Account Guard":
                after_claude_mb += mb

        # Core Claude auth/API still protected
        for core_host in ("api.anthropic.com", "claude.ai", "anthropic.auth0.com"):
            self.assertEqual(_evaluate_first_match(after_chain, core_host)[1], "🔐 Claude Account Guard")
        # Bulk downloads offloaded to DIRECT; narrow telemetry rejected; unrelated shared infra freed
        self.assertEqual(_evaluate_first_match(after_chain, "downloads.claude.ai")[1], "🎯 全球直連")
        self.assertEqual(_evaluate_first_match(after_chain, "browser-intake-us5-datadoghq.com")[1], "⛔ 拒絕")
        self.assertEqual(_evaluate_first_match(after_chain, "o1158394.ingest.us.sentry.io")[1], "⛔ 拒絕")
        self.assertEqual(_evaluate_first_match(after_chain, "app.sentry.io")[1], "🐟 漏網之魚")
        self.assertEqual(_evaluate_first_match(after_chain, "api.datadoghq.com")[1], "🐟 漏網之魚")
        self.assertGreater(before_claude_mb - after_claude_mb, 16000.0)


if __name__ == "__main__":
    unittest.main()
