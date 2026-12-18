from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import yaml


ROOT = Path(__file__).resolve().parents[1]
POLICY = ROOT / "setup/openclash/block-page/policy.rb"
CATALOG = ROOT / "internal/config/ai-routing"


@unittest.skipUnless(shutil.which("ruby"), "OpenClash overwrites require Ruby")
class NoticePolicyTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.settings = subprocess.check_output(
            ["ruby", str(POLICY), "build", "5053", "18083"], text=True
        )
        cls.policy = yaml.safe_load(cls.settings)

    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.profile = Path(directory.name) / "profile.yaml"
        self.options = Path(directory.name) / "policy.yaml"
        self.options.write_text(self.settings, encoding="utf-8")
        self.domains = Path(directory.name) / "domains.json"
        self.domains.write_text('{"values":{}}', encoding="utf-8")
        ubus = Path(directory.name) / "ubus"
        ubus.write_text(
            '#!/bin/sh\n[ "$*" = \'call uci get {"config":"dhcp","type":"domain"}\' ] || exit 2\n'
            'cat "${0%/*}/domains.json"\n',
            encoding="utf-8",
        )
        ubus.chmod(0o700)
        self.enterContext(patch.dict(os.environ, PATH=directory.name + os.pathsep + os.environ["PATH"]))
        self.original = {
            "dns": {
                "nameserver": ["tls://dns.example"],
                "fake-ip-filter": ["rule-set:oc-cn-domain"],
                "nameserver-policy": {"+.example": ["tls://private.example"]},
            },
            "rules": [
                "GEOSITE,openai,🤖 ChatGPT",
                "RULE-SET,AI_Claude_Classical,🔐 Claude Account Guard",
                "GEOSITE,category-ntp,🔐 Claude Account Guard",
                "GEOSITE,category-ntp,Other",
                "RULE-SET,Flow_Music_Classical 2,🎵 Flow Music",
                "RULE-SET,Custom_Direct_Domain,Other",
                "MATCH,Other",
            ],
            "proxy-groups": [
                {"name": "🤖 ChatGPT", "type": "select", "proxies": ["Stable", "REJECT"]},
                {
                    "name": "🤖 Perplexity",
                    "type": "select",
                    "proxies": [self.policy["direct"], "Stable", "DIRECT"],
                },
                {"name": "Other", "type": "select", "proxies": ["DIRECT"]},
            ],
        }

    def apply_policy(self) -> dict:
        self.profile.write_text(json.dumps(self.original, ensure_ascii=False), encoding="utf-8")
        command = ["ruby", str(POLICY), "apply", str(self.profile), str(self.options)]
        subprocess.run(command, check=True)
        first = self.profile.read_bytes()
        subprocess.run(command, check=True)
        self.assertEqual(first, self.profile.read_bytes())
        return yaml.safe_load(first)

    def test_guards_follow_their_selector_and_preserve_unrelated_rules(self) -> None:
        rendered = self.apply_policy()
        self.assertEqual(
            rendered["rules"],
            [
                "GEOSITE,openai,🤖 ChatGPT",
                "AND,((NETWORK,UDP),(DST-PORT,443),(GEOSITE,openai)),REJECT",
                "RULE-SET,AI_Claude_Classical,🔐 Claude Account Guard",
                "AND,((NETWORK,UDP),(DST-PORT,443),(RULE-SET,AI_Claude_Classical)),REJECT",
                "GEOSITE,category-ntp,Other",
                "RULE-SET,Flow_Music_Classical 2,🎵 Flow Music",
                "AND,((NETWORK,UDP),(DST-PORT,443),(RULE-SET,Flow_Music_Classical 2)),REJECT",
                "RULE-SET,Custom_Direct_Domain,Other",
                "MATCH,Other",
            ],
        )
        groups = rendered["proxy-groups"]
        self.assertEqual(groups[0], self.original["proxy-groups"][0])
        self.assertEqual(groups[1]["proxies"], ["DIRECT · AI blocked", "Stable"])
        self.assertEqual(groups[2], self.original["proxy-groups"][2])
        rematch, sink = rendered["proxies"]
        self.assertEqual(rematch["name"], groups[1]["proxies"][0])
        self.assertEqual((sink["server"], sink["port"]), ("127.0.0.1", 18083))
        self.assertEqual(
            rendered["sub-rules"][rematch["target-sub-rule"]],
            [f"AND,((NETWORK,TCP),(DST-PORT,80)),{sink['name']}", "MATCH,REJECT"],
        )

    def test_dns_uses_adguard_for_public_exclusions_and_dnsmasq_for_local_names(self) -> None:
        dns = self.apply_policy()["dns"]
        declaration = json.loads((CATALOG / "dns.json").read_text(encoding="utf-8"))
        self.assertEqual(declaration["fakeIpRange"], "10.12.0.1/16")
        self.assertEqual(dns["nameserver"], self.original["dns"]["nameserver"])
        self.assertEqual(dns["direct-nameserver"], ["127.0.0.1:5053#DIRECT"])
        self.assertFalse(dns["direct-nameserver-follow-policy"])
        self.assertIn("rule-set:oc-cn-domain", dns["fake-ip-filter"])
        self.assertEqual(dns["nameserver-policy"]["+.example"], ["tls://private.example"])
        for zone in ("+.lan", "*", "+.10.in-addr.arpa"):
            self.assertIn(zone, dns["fake-ip-filter"])
            self.assertEqual(dns["nameserver-policy"][zone], ["127.0.0.1:53#DIRECT"])
        for zone in ("+.ytimg.com", "+.youtube.com", "+.googlevideo.com", "youtubei.googleapis.com",
                     "accounts.google.com", "play.google.com", "+.challenges.cloudflare.com"):
            self.assertIn(zone, declaration["fakeIpFilter"])
            self.assertIn(zone, dns["fake-ip-filter"])
            self.assertEqual(dns["nameserver-policy"][zone], dns["direct-nameserver"])
        for zone in ("+.google.com", "+.play.google.com", "+.googleapis.com", "+.openai.com", "+.cloudflare.com",
                     "gemini.google.com", "gemini.gstatic.com", "+.gstatic.com", "*.gstatic.com"):
            self.assertNotIn(zone, dns["fake-ip-filter"])
            self.assertNotIn(zone, dns["nameserver-policy"])

    def test_turnstile_zone_on_443_skips_only_pinned_aggregate_and_its_matching_guard(self) -> None:
        projection = yaml.safe_load((CATALOG / "projections/mihomo.yaml").read_text(encoding="utf-8"))
        upstream = json.loads((CATALOG / "sources/upstream-sources.json").read_text(encoding="utf-8"))
        aggregate = projection["ruleProviders"][projection["aiAllRuleset"]]
        source = upstream["sources"][projection["sources"][aggregate["source"]]["manifestSource"]]
        url = f"{source['rawBaseUrl']}/{source['revision']}/{aggregate['path']}"
        group = projection["iniMvp"]["aiOtherGroup"]
        provider = {"type": "http", "behavior": "classical", "url": url}
        self.original["rule-providers"] = {"all": provider, "renamed": provider}
        before = "RULE-SET,Privacy_Guard_Classical,REJECT"
        after = ["RULE-SET,Custom_Proxy_Domain,Other", "MATCH,Other"]
        for name, guarded in (("all", False), ("all", True), ("renamed", True)):
            with self.subTest(name=name, guarded=guarded):
                raw = f"RULE-SET,{name}"
                guard = f"AND,((NETWORK,UDP),(DST-PORT,443),({raw})),REJECT"
                self.original["rules"] = [before, f"{raw},{group}", *([guard] if guarded else []), *after]
                predicate = f"AND,(({raw}),(NOT,((AND,((DOMAIN-SUFFIX,challenges.cloudflare.com),(DST-PORT,443))))))"
                self.assertEqual(self.apply_policy()["rules"], [
                    before, f"{predicate},{group}", f"AND,((NETWORK,UDP),(DST-PORT,443),({predicate})),REJECT", *after
                ])
        for changes in ({"type": "file"}, {"url": url + ".other"}, {"behavior": "domain"}):
            with self.subTest(changes=changes):
                self.original["rule-providers"][name] = {**provider, **changes}
                self.assertEqual(self.apply_policy()["rules"], self.original["rules"])
        self.original["rule-providers"][name] = provider
        self.original["rules"] = [f"RULE-SET,{name},Other", *after]
        self.assertEqual(self.apply_policy()["rules"], self.original["rules"])

    def test_dhcp_domain_records_bypass_fake_ip_for_exact_names_only(self) -> None:
        records = {
            "home": {"name": "Portal.home.test. id.portal.home.test", "ip": "192.168.1.1"},
            "alias": {"name": ["portal.home.test", "docs.home.test"], "ip": "192.168.1.2"},
            "guest": {"name": "guest.home.test", "ip": "192.168.2.1", "instance": "guest"},
            "empty": {"name": "empty.home.test"},
        }
        self.domains.write_text(json.dumps({"values": records}), encoding="utf-8")
        dns = self.apply_policy()["dns"]
        for name in ("portal.home.test", "id.portal.home.test", "docs.home.test"):
            self.assertEqual(dns["fake-ip-filter"].count(name), 1)
            self.assertEqual(dns["nameserver-policy"][name], ["127.0.0.1:53#DIRECT"])
        for name in ("+.home.test", "+.portal.home.test", "guest.home.test", "empty.home.test"):
            self.assertNotIn(name, dns["fake-ip-filter"])
            self.assertNotIn(name, dns["nameserver-policy"])

    def test_dhcp_failures_and_unsafe_patterns_preserve_the_input(self) -> None:
        before = json.dumps(self.original, ensure_ascii=False)
        self.profile.write_text(before, encoding="utf-8")
        for name in ("+.home.test", "*.test", "rule-set:all", "youtubei.googleapis.com", None):
            with self.subTest(name=name):
                if name is None:
                    self.domains.unlink()
                else:
                    record = {"name": name, "ip": "192.168.1.1"}
                    self.domains.write_text(json.dumps({"values": {"local": record}}), encoding="utf-8")
                result = subprocess.run(
                    ["ruby", str(POLICY), "apply", str(self.profile), str(self.options)], capture_output=True
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.profile.read_text(encoding="utf-8"), before)

    def test_only_exact_obsolete_provider_urls_are_migrated(self) -> None:
        updates = self.policy["provider_updates"]
        projection = yaml.safe_load((CATALOG / "projections/mihomo.yaml").read_text(encoding="utf-8"))
        source = projection["sources"]["local-rules"]
        self.original["rule-providers"] = {
            name: {"type": "http", "url": update["from"]} for name, update in updates.items()
        }
        rendered = self.apply_policy()
        self.assertEqual(set(updates), {"Flow_Music_Classical", "AI_OpenCode_Classical"})
        for name, update in updates.items():
            path = projection["ruleProviders"][name]["path"]
            expected = f"{source['rawBaseUrl']}/{source['revision']}/{path}"
            self.assertNotEqual(update["from"], expected)
            self.assertEqual(rendered["rule-providers"][name]["url"], expected)
        self.original["rule-providers"]["Flow_Music_Classical"]["url"] = "https://local.example/flow"
        self.original["rule-providers"]["AI_OpenCode_Classical"]["type"] = "file"
        self.assertEqual(self.apply_policy()["rule-providers"], self.original["rule-providers"])

    def test_conflicts_leave_input_untouched(self) -> None:
        for conflicting in (
            {"dns": {"fake-ip-filter-mode": "whitelist"}},
            {"dns": {"nameserver-policy": {"+.ytimg.com": ["other"]}}},
            {"proxies": [{"name": "AI HTTP notice", "type": "direct"}]},
            {"sub-rules": {"ai-direct-notice": ["MATCH,DIRECT"]}},
            {"rules": [*self.original["rules"], "AND,((NETWORK,UDP),(DST-PORT,443),(GEOSITE,openai)),REJECT"]},
        ):
            with self.subTest(conflicting=conflicting):
                before = json.dumps({**self.original, **conflicting}, ensure_ascii=False)
                self.profile.write_text(before, encoding="utf-8")
                process = subprocess.run(
                    ["ruby", str(POLICY), "apply", str(self.profile), str(self.options)],
                    capture_output=True,
                )
                self.assertNotEqual(process.returncode, 0)
                self.assertEqual(self.profile.read_text(encoding="utf-8"), before)
