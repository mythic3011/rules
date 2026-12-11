import unittest
from unittest.mock import patch
from pathlib import Path
import tempfile

from internal.python.generate_adblock_outputs import (
    ROOT,
    apply_policies,
    build_dnsmasq,
    build_hosts,
    classify_rule_asset,
    collect_domains,
    normalize_domain,
    parse_domainswild2,
    parse_dnsmasq_conf,
    parse_hosts,
    parse_adblock_domains,
    parse_plain_domains,
    prune_covered_subdomains,
)


class TestGenerateAdblockOutputs(unittest.TestCase):
    def test_normalize_domain(self):
        self.assertEqual(normalize_domain("||example.com^"), "example.com")
        self.assertEqual(normalize_domain("0.0.0.0 bad-site.com"), None)  # Invalid characters
        self.assertEqual(normalize_domain("address=/domain.com/"), "domain.com")
        self.assertIsNone(normalize_domain("# comment"))
        self.assertIsNone(normalize_domain("invalid_domain!"))

    def test_parsers(self):
        wild_text = "||example.com^\n!comment\n#comment\nsub.example.org"
        self.assertEqual(parse_domainswild2(wild_text), {"example.com", "sub.example.org"})

        dnsmasq_text = "address=/ad1.com/\nserver=/ad2.org/\n#comment"
        self.assertEqual(parse_dnsmasq_conf(dnsmasq_text), {"ad1.com", "ad2.org"})

        hosts_text = "127.0.0.1 ad3.com ad4.org\n#comment"
        self.assertEqual(parse_hosts(hosts_text), {"ad3.com", "ad4.org"})

        adblock_text = "||ad5.com^\n!comment\n@@||allowed.com^\nad6.org$script"
        self.assertEqual(parse_adblock_domains(adblock_text), {"ad5.com", "ad6.org"})

        plain_text = "ad7.com\nad8.org\n#comment"
        self.assertEqual(parse_plain_domains(plain_text), {"ad7.com", "ad8.org"})

    def test_parsers_reject_cosmetic_paths_badfilter_and_hosts_comments(self):
        self.assertEqual(
            parse_adblock_domains(
                "||good.example^\n"
                "youtube.com##.ad\n"
                "example.com#@#.ad\n"
                "||cdn.example.com/ads.js\n"
                "||bad.example^$badfilter\n"
                "||ctx.example^$domain=other.example\n"
            ),
            {"good.example"},
        )
        self.assertEqual(
            parse_hosts("0.0.0.0 block.example # note evil.example\n192.0.2.10 notblock.example\n"),
            {"block.example"},
        )
        self.assertEqual(
            parse_dnsmasq_conf("address=/ok.example/\nserver=/ok2.example/#\nserver=/upstream.example/1.1.1.1\n"),
            {"ok.example", "ok2.example"},
        )

    def test_multiline_yaml_sources_and_policies_parse_accurately(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            config_path = Path(tmpdir) / "sources.yaml"
            config_path.write_text(
                "sources:\n"
                "  - enabled: false\n"
                "    id: disabled_src\n"
                "    priority: 10\n"
                "    format: domainswild2\n"
                "    url: https://example.com/off.txt\n"
                "  - enabled: true\n"
                "    id: enabled_src\n"
                "    priority: 20\n"
                "    format: plain_domains\n"
                "    url: https://example.com/on.txt\n",
                encoding="utf-8",
            )
            with patch("internal.python.generate_adblock_outputs.fetch_text", return_value="on.example\n"):
                all_domains, entries, _ = collect_domains(config_path)
            self.assertEqual(all_domains, {"on.example"})
            self.assertEqual([e["id"] for e in entries], ["enabled_src"])

        from internal.python.generate_adblock_outputs import parse_yaml_tree

        parsed = parse_yaml_tree(
            "global:\n"
            "  exclude_suffix:\n"
            "    - example.org # inline comment\n"
        )
        self.assertEqual(parsed["global"]["exclude_suffix"], ["example.org"])

    @patch("internal.python.generate_adblock_outputs.fetch_text")
    def test_collect_domains_concurrent(self, mock_fetch_text):
        def mock_fetch(url):
            if "source1" in url:
                return "||domain1.com^\n||domain2.com^"
            if "source2" in url:
                return "address=/domain3.com/"
            return ""

        mock_fetch_text.side_effect = mock_fetch

        yaml_content = """sources:
  - id: s1
    enabled: true
    priority: 10
    format: domainswild2
    url: https://example.com/source1.txt
  - id: s2
    enabled: true
    priority: 20
    format: dnsmasq_conf
    url: https://example.com/source2.txt
"""
        with tempfile.TemporaryDirectory() as tmpdir:
            config_path = Path(tmpdir) / "sources.yaml"
            config_path.write_text(yaml_content, encoding="utf-8")

            all_domains, source_entries, counts = collect_domains(config_path)

            self.assertEqual(all_domains, {"domain1.com", "domain2.com", "domain3.com"})
            self.assertEqual(len(source_entries), 2)
            self.assertEqual(source_entries[0]["id"], "s1")
            self.assertEqual(source_entries[0]["count"], 2)
            self.assertEqual(source_entries[1]["id"], "s2")
            self.assertEqual(source_entries[1]["count"], 1)
            self.assertEqual(counts, {"s1": 2, "s2": 1})

    def test_classify_rule_asset_covers_dns_and_rule_layouts(self):
        cases = {
            "dns/adblock.hosts.txt": ("domain", "adblock_pipeline", True),
            "dns/adblock.dnsmasq.conf": ("domain", "adblock_pipeline", True),
            "dns/local_allowlist.txt": ("domain", "local_override", True),
            "rule/Ads_Lite_Domain.mrs": ("unsupported", "binary_rule_provider", False),
            "rule/Custom_Direct_Domain.yaml": ("domain", "domain_rule_provider", True),
            "rule/Custom_Direct_IP.yaml": ("cidr", "ip_rule_provider", True),
            "rule/Custom_Direct_Classical.yaml": ("mixed", "classical_rule_provider", True),
            "rule/Custom_Direct_Classical_Port.yaml": ("unsupported", "port_rule_provider", False),
            "rule/IPTVMainland_Domain.list": ("domain", "raw_rule_list", True),
            "rule/Custom_Direct.list": ("unsupported", "raw_rule_list", False),
        }
        for rel, (asset_class, rule_source, searchable) in cases.items():
            classified = classify_rule_asset(ROOT / rel)
            self.assertEqual(classified["asset_class"], asset_class, rel)
            self.assertEqual(classified["rule_source"], rule_source, rel)
            self.assertEqual(classified["searchable"], searchable, rel)
            self.assertEqual(classified["path"], rel)

        unknown = classify_rule_asset(ROOT / "README.md")
        self.assertEqual(unknown["asset_class"], "unsupported")
        self.assertEqual(unknown["rule_source"], "unknown")

    def test_apply_policies_include_overrides_exclude_and_adds_exact(self):
        policies = {
            "global": {
                "include_exact": ["keep.example"],
                "include_suffix": ["allowed.test"],
                "include_keyword": ["keepme"],
                "exclude_exact": ["drop.example", "keep.example"],
                "exclude_suffix": ["blocked.test"],
                "exclude_keyword": ["tracker"],
            },
            "categories": {
                "adblock": {
                    "include_exact": ["force.example"],
                    "exclude_keyword": ["ads"],
                }
            },
        }
        domains = {
            "keep.example",
            "drop.example",
            "ok.allowed.test",
            "bad.blocked.test",
            "foo-keepme.com",
            "ads.vendor.com",
            "clean.example",
        }
        result = apply_policies(domains, "adblock", policies)
        self.assertIn("keep.example", result)
        self.assertIn("force.example", result)
        self.assertIn("ok.allowed.test", result)
        self.assertIn("foo-keepme.com", result)
        self.assertIn("clean.example", result)
        self.assertNotIn("drop.example", result)
        self.assertNotIn("bad.blocked.test", result)
        self.assertNotIn("ads.vendor.com", result)

    def test_build_dnsmasq_prunes_covered_subdomains_while_hosts_preserves_all(self) -> None:
        domains = sorted(
            [
                "ads.example.com",
                "deep.ads.example.com",
                "example.com",
                "other.example.org",
                "sub.other.example.org",
            ]
        )
        self.assertEqual(
            prune_covered_subdomains(domains),
            ["example.com", "other.example.org"],
        )
        summary = {
            "category": "adblock",
            "generated_at": "2026-12-06T00:00:00Z",
            "final_domain_count": len(domains),
            "sources": [],
        }

        dnsmasq_output = build_dnsmasq(domains, summary)
        hosts_output = build_hosts(domains, summary)

        self.assertIn("# TOTAL: 2", dnsmasq_output)
        self.assertIn("address=/example.com/", dnsmasq_output)
        self.assertIn("address=/other.example.org/", dnsmasq_output)
        self.assertNotIn("address=/ads.example.com/", dnsmasq_output)
        self.assertNotIn("address=/deep.ads.example.com/", dnsmasq_output)
        self.assertNotIn("address=/sub.other.example.org/", dnsmasq_output)

        self.assertIn("# TOTAL: 5", hosts_output)
        for domain in domains:
            self.assertIn(f"0.0.0.0 {domain}", hosts_output)


if __name__ == "__main__":
    unittest.main()
