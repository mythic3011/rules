from __future__ import annotations

import copy
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
ADBLOCK = ROOT / "setup/openclash/scripts/apply_adblock_dnsmasq.sh"
POLICY = ROOT / "shell/apps/openclash-guard/policy.sh"
JSON_LIB = ROOT / "shell/lib/json.sh"
FIXTURE = ROOT / "tests/fixtures/synthetic/openclash-guard/policy.json"


class SecurityInputBoundaryTests(unittest.TestCase):
    def run_adblock(self, command: str, *args: str, env=None):
        # Load the actual functions without invoking the router-only entry point.
        source = ADBLOCK.read_text().rsplit('\nmain "$@"', 1)[0]
        return subprocess.run(
            ["sh", "-s", "--", *args], input=source + "\n" + command,
            text=True, capture_output=True, env={**os.environ, **(env or {})},
        )

    def test_manifest_selectors_cannot_execute_shell(self):
        with tempfile.TemporaryDirectory() as directory:
            marker = Path(directory) / "executed"
            for function in ("env_bool", "env_or_default"):
                for selector in (f'a}};touch {marker};#', "PATH", "$(id)"):
                    with self.subTest(function=function, selector=selector):
                        result = self.run_adblock(f'{function} "$1" false', selector, env={"a": "set"})
                        self.assertNotEqual(result.returncode, 0)
                        self.assertFalse(marker.exists())

    def test_supported_selectors_preserve_local_settings(self):
        result = self.run_adblock('env_bool ENABLE_ADBLOCK false', env={"ENABLE_ADBLOCK": "yes"})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "1")
        result = self.run_adblock('env_or_default HOSTS_TARGET_FILE ignored', env={"HOSTS_TARGET_FILE": "/tmp/custom.hosts"})
        self.assertEqual(result.stdout.strip(), "/tmp/custom.hosts")

    def test_dnsmasq_download_rejects_directives_and_preserves_existing_file(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "rules-test.dnsmasq.conf"
            target.write_text("existing\n")
            result = self.run_adblock(
                'TARGET_DIR="$1"\ncurl() { for output do :; done; printf "conf-script=/tmp/evil\\n" > "$output"; printf 200; }\n'
                'sync_conf rules-test.dnsmasq.conf https://example.invalid/test', directory,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(target.read_text(), "existing\n")

    def test_redirect_response_is_not_installed(self):
        result = self.run_adblock('curl() { printf 302; }\nfetch_https_file https://example.invalid/test unused')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("HTTP 200", result.stderr)

    def test_dnsmasq_output_names_cannot_escape_target(self):
        result = self.run_adblock('sync_conf "$1" https://example.invalid/test', "rules-../../escape")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("invalid dnsmasq output name", result.stderr)

    def test_failed_manifest_keeps_installed_blocks(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "rules-existing.dnsmasq.conf"
            target.write_text("address=/example.invalid/\n")
            result = self.run_adblock(
                'MANIFEST_FILE="$2"\n'
                'detect_dnsmasq_dir() { printf "%s" "$test_target"; }\n'
                'apply_manifest_dnsmasq_confs() { return 1; }\n'
                'test_target="$1"\napply_manifest', directory,
                str(ROOT / "setup/openclash/scripts/manifests/adblock.json"),
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(target.read_text(), "address=/example.invalid/\n")
            self.assertEqual(list(Path(directory).glob(".rules-stage.*")), [])

    def test_malformed_manifest_cannot_delete_installed_rules(self):
        canonical = json.loads((ROOT / "setup/openclash/scripts/manifests/adblock.json").read_text())
        cases = [{}, [], None, {"dnsmasq_confs": []}]
        for field, value in (
            ("dnsmasq_confs", {}), ("hosts_sections", {}),
            ("hosts_sections", [{"name": "rules-adblock", "sources": "invalid"}]),
        ):
            candidate = copy.deepcopy(canonical)
            candidate[field] = value
            cases.append(candidate)
        for field, value in (("enabled_default", "false"), ("name", "bad\nname"), ("url", None)):
            candidate = copy.deepcopy(canonical)
            candidate["dnsmasq_confs"][0][field] = value
            cases.append(candidate)
        for collection in ("dnsmasq_confs", "hosts_sections"):
            candidate = copy.deepcopy(canonical)
            candidate[collection].append(copy.deepcopy(candidate[collection][0]))
            cases.append(candidate)
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "rules-existing.dnsmasq.conf"
            manifest = Path(directory) / "manifest.json"
            for candidate in cases:
                with self.subTest(manifest=candidate):
                    target.write_text("address=/existing.example/\n")
                    manifest.write_text(json.dumps(candidate))
                    result = self.run_adblock(
                        'MANIFEST_FILE="$2"\n'
                        'detect_dnsmasq_dir() { printf "%s" "$test_target"; }\n'
                        'curl() { for output do :; done; printf "address=/new.example/\\n" > "$output"; printf 200; }\n'
                        'test_target="$1"\napply_manifest', directory, str(manifest),
                    )
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertEqual(target.read_text(), "address=/existing.example/\n")
                    self.assertEqual(list(Path(directory).glob(".rules-stage.*")), [])

    def test_manifest_contract_accepts_canonical_and_local_disable(self):
        canonical = ROOT / "setup/openclash/scripts/manifests/adblock.json"
        result = self.run_adblock('validate_manifest "$1"', str(canonical))
        self.assertEqual(result.returncode, 0, result.stderr)
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "rules-disabled.dnsmasq.conf"
            target.write_text("address=/disabled.example/\n")
            result = self.run_adblock(
                'MANIFEST_FILE="$2"\n'
                'detect_dnsmasq_dir() { printf "%s" "$test_target"; }\n'
                'test_target="$1"\napply_manifest', directory, str(canonical),
                env={"ENABLE_ADBLOCK": "0", "ENABLE_TRACKING_BLOCK": "0",
                     "ENABLE_TELEMETRY_BLOCK": "0", "ENABLE_MALWARE_BLOCK": "0",
                     "ENABLE_HOSTS_MERGE": "0", "ENABLE_ADOBE_REMOTE": "0"},
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(target.exists())

    def test_dnsmasq_grammar_accepts_generated_artifacts(self):
        for artifact in sorted((ROOT / "dns").glob("*.dnsmasq.conf")):
            with self.subTest(artifact=artifact.name):
                result = self.run_adblock('validate_dnsmasq_conf "$1"', str(artifact))
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_failed_legacy_download_keeps_installed_blocks(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "rules-existing.dnsmasq.conf"
            target.write_text("address=/existing.example/\n")
            result = self.run_adblock(
                'detect_dnsmasq_dir() { printf "%s" "$test_target"; }\n'
                'sync_conf() { return 1; }\n'
                'test_target="$1"\napply_legacy', directory,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(target.read_text(), "address=/existing.example/\n")
            self.assertEqual(list(Path(directory).glob(".rules-stage.*")), [])

    def test_staged_updates_replace_enabled_and_prune_stale_outputs(self):
        with tempfile.TemporaryDirectory() as directory:
            stale = Path(directory) / "rules-stale.dnsmasq.conf"
            stale.write_text("address=/stale.example/\n")
            for name in ("adblock", "tracking"):
                (Path(directory) / f"rules-{name}.dnsmasq.conf").write_text("old\n")
            result = self.run_adblock(
                'detect_dnsmasq_dir() { printf "%s" "$test_target"; }\n'
                'sync_conf() { printf "address=/new.example/\\n" > "$TARGET_DIR/$1"; }\n'
                'test_target="$1"\napply_legacy', directory,
                env={"ENABLE_ADBLOCK": "1", "ENABLE_TRACKING_BLOCK": "1"},
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(stale.exists())
            for name in ("adblock", "tracking"):
                self.assertEqual((Path(directory) / f"rules-{name}.dnsmasq.conf").read_text(),
                                 "address=/new.example/\n")
            self.assertEqual(list(Path(directory).glob(".rules-stage.*")), [])

    def test_hosts_manifest_cannot_choose_destination_or_sed_expression(self):
        with tempfile.TemporaryDirectory() as directory:
            local = Path(directory) / "local.hosts"
            attacker = Path(directory) / "attacker.hosts"
            manifest = Path(directory) / "manifest.json"
            manifest.write_text(json.dumps({"hosts_sections": [{
                "name": "rules-adblock", "enabled_default": True,
                "target_file_default": str(attacker), "tag_begin": "/e touch injected",
                "sources": [{"title": "test", "url": "https://example.invalid/hosts"}],
            }]}))
            result = self.run_adblock(
                'MANIFEST_FILE="$1"\ndownload_to_temp() { mktemp; }\n'
                'apply_manifest_hosts_sections', str(manifest),
                env={"HOSTS_TARGET_FILE": str(local)},
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(attacker.exists())
            self.assertIn("# RULES-ADBLOCK-HOSTS START", local.read_text())

    def test_hosts_reject_remapping_and_preserve_existing_file(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "local.hosts"
            source = Path(directory) / "download.hosts"
            target.write_text("127.0.0.1 localhost\n")
            source.write_text("203.0.113.10 login.example.org\n")
            result = self.run_adblock(
                'replace_tagged_section_from_file "$1" "$HOSTS_TAG_BEGIN" "$HOSTS_TAG_END" rules-adblock "$2"',
                str(target), str(source),
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(target.read_text(), "127.0.0.1 localhost\n")

    def test_hosts_update_rejects_unbalanced_tags_and_ignores_remote_markers(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "local.hosts"
            source = Path(directory) / "download.hosts"
            original = "127.0.0.1 localhost\n# RULES-ADBLOCK-HOSTS START\n0.0.0.0 old.example\n"
            target.write_text(original)
            source.write_text("# RULES-ADBLOCK-HOSTS END\n0.0.0.0 blocked.example\n")
            command = 'replace_tagged_section_from_file "$1" "$HOSTS_TAG_BEGIN" "$HOSTS_TAG_END" rules-adblock "$2"'
            result = self.run_adblock(command, str(target), str(source))
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(target.read_text(), original)
            target.write_text("127.0.0.1 localhost\n")
            target.chmod(0o640)
            result = self.run_adblock(command, str(target), str(source))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(target.read_text().count("# RULES-ADBLOCK-HOSTS END"), 1)
            self.assertIn("0.0.0.0 blocked.example", target.read_text())
            self.assertEqual(target.stat().st_mode & 0o777, 0o640)
            self.assertEqual(list(Path(directory).glob("local.hosts.*")), [])

    def test_failed_hosts_publish_preserves_installed_contents(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "local.hosts"
            source = Path(directory) / "download.hosts"
            target.write_text("127.0.0.1 localhost\n")
            source.write_text("0.0.0.0 blocked.example\n")
            result = self.run_adblock(
                'mv() { return 1; }\n'
                'replace_tagged_section_from_file "$1" "$HOSTS_TAG_BEGIN" "$HOSTS_TAG_END" rules-adblock "$2"',
                str(target), str(source),
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(target.read_text(), "127.0.0.1 localhost\n")
            self.assertEqual(list(Path(directory).glob("local.hosts.*")), [])

    def test_nft_metadata_is_validated_before_loading(self):
        original = json.loads(FIXTURE.read_text())
        cases = [(None, None), ("commentPrefix", 'foo" }; flush ruleset; #'),
                 ("commentPrefix", "bad\nvalue"), ("table", "x;flush ruleset"),
                 ("table", "1invalid"), ("family", "inet; flush ruleset")]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "policy.json"
            for field, value in cases:
                policy = json.loads(json.dumps(original))
                if field:
                    policy["nft"][field] = value
                path.write_text(json.dumps(policy))
                with self.subTest(field=field, value=value):
                    result = subprocess.run(
                        ["sh", "-c", '. "$1"; . "$2"; guard_policy_load "$3"',
                         "test", str(JSON_LIB), str(POLICY), str(path)],
                        capture_output=True, text=True, env={**os.environ, "JSON_FORCE_AWK": "1"},
                    )
                    if field is None:
                        self.assertEqual(result.returncode, 0, result.stderr)
                    else:
                        self.assertNotEqual(result.returncode, 0)

    def test_gaming_lists_reject_nft_syntax_and_out_of_range_values(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "policy.json"
            cases = [("udpPorts", ["3074 }; flush ruleset; #"]),
                     ("protectedUdpPorts", [65536]), ("udpSourcePorts", [0]),
                     ("udpDestinationPorts", ["12 34"]),
                     ("destinationCidrs", ["203.0.113.0/24; flush ruleset"]),
                     ("destinationCidrs", ["999.0.0.1/24"]),
                     ("destinationCidrs", ["203.0.113.0/33"])]
            for field, value in cases:
                policy = json.loads(FIXTURE.read_text())
                policy["gaming"][field] = value
                path.write_text(json.dumps(policy))
                with self.subTest(field=field, value=value):
                    result = subprocess.run(
                        ["sh", "-c", '. "$1"; . "$2"; guard_policy_load "$3"',
                         "test", str(JSON_LIB), str(POLICY), str(path)],
                        capture_output=True, text=True,
                        env={**os.environ, "JSON_FORCE_AWK": "1"},
                    )
                    self.assertNotEqual(result.returncode, 0)

    def test_adblock_contract_rejects_all_disabled_and_tampered_manifests(self):
        canonical = json.loads((ROOT / "setup/openclash/scripts/manifests/adblock.json").read_text())
        all_disabled = copy.deepcopy(canonical)
        for item in all_disabled["dnsmasq_confs"]:
            item["enabled_default"] = False
        bad_env = copy.deepcopy(canonical)
        bad_env["dnsmasq_confs"][0]["enabled_env"] = "PATH"
        bad_section = copy.deepcopy(canonical)
        bad_section["hosts_sections"][0]["name"] = "arbitrary-section"

        with tempfile.TemporaryDirectory() as directory:
            manifest_path = Path(directory) / "manifest.json"
            for label, payload in (
                ("all-disabled", all_disabled),
                ("bad-env", bad_env),
                ("bad-section", bad_section),
            ):
                with self.subTest(case=label):
                    manifest_path.write_text(json.dumps(payload))
                    result = self.run_adblock('validate_manifest "$1"', str(manifest_path))
                    self.assertNotEqual(result.returncode, 0)

    def test_adblock_hosts_comments_template_expansion_and_tamper_failclosed(self):
        with tempfile.TemporaryDirectory() as directory:
            hosts_in = Path(directory) / "hosts.txt"
            conf_out = Path(directory) / "rules.conf"
            hosts_in.write_text("0.0.0.0 ad.example.com # inline.comment.invalid\n")
            res_hosts = self.run_adblock(
                'hosts_to_dnsmasq_conf test "$1" "$2"',
                str(hosts_in),
                str(conf_out),
            )
            self.assertEqual(res_hosts.returncode, 0, res_hosts.stderr)
            rendered = conf_out.read_text()
            self.assertIn("address=/ad.example.com/", rendered)
            self.assertNotIn("inline.comment.invalid", rendered)

            res_tpl = self.run_adblock(
                'expand_template "https://example.com/${RULES_REPO}/${RULES_BRANCH}&x"',
                env={
                    "RULES_REPO": "owner/repo",
                    "RULES_BRANCH": "feat|test&1",
                    "CDN_BASE": "https://cdn.example.invalid/a|b&c",
                },
            )
            self.assertEqual(res_tpl.returncode, 0, res_tpl.stderr)
            self.assertEqual(
                res_tpl.stdout,
                "https://example.com/owner/repo/feat|test&1&x",
            )

            installed = Path(directory) / "rules-adblock.dnsmasq.conf"
            installed.write_text("address=/keep.example/\n")
            fake_curl = Path(directory) / "curl"
            fake_curl.write_text(
                "#!/bin/sh\n"
                "dest=\n"
                'while [ "$#" -gt 0 ]; do case "$1" in -o) dest=$2; shift 2;; *) shift;; esac; done\n'
                "printf '{\"dnsmasq_confs\": []}' > \"$dest\"\n"
                "printf 200\n"
            )
            fake_curl.chmod(0o755)
            tamper_res = subprocess.run(
                ["sh", str(ADBLOCK)],
                capture_output=True,
                text=True,
                env={
                    **os.environ,
                    "PATH": f"{directory}:{os.environ['PATH']}",
                    "ALLOW_LEGACY_FALLBACK": "1",
                    "LOCK_DIR": str(Path(directory) / "lock"),
                    "HOSTS_TARGET_FILE": str(Path(directory) / "hosts"),
                    "CDN_BASE": "https://example.invalid/cdn",
                    "MANIFEST_URL": "https://example.invalid/bad.json",
                },
            )
            self.assertNotEqual(tamper_res.returncode, 0)
            self.assertIn("refusing legacy fallback", tamper_res.stderr)
            self.assertEqual(installed.read_text(), "address=/keep.example/\n")

    def test_ai_failclosed_and_cron_and_installer_validation(self):
        failclosed = ROOT / "setup/openclash/scripts/apply_ai_failclosed.sh"
        failclosed_src = failclosed.read_text().rsplit('\nmain "$@"', 1)[0]
        res_flag = subprocess.run(
            ["sh", "-s", "--"],
            input=failclosed_src + '\nenv_flag ENABLE_AI_FAILCLOSED_CLAUDE\n',
            text=True,
            capture_output=True,
            env={**os.environ, "ENABLE_AI_FAILCLOSED_CLAUDE": "yes"},
        )
        self.assertEqual(res_flag.returncode, 0, res_flag.stderr)
        self.assertEqual(res_flag.stdout.strip(), "1")

        # openclash_running must return false for "not running" and true for "running"
        with tempfile.TemporaryDirectory() as directory:
            temp_dir = Path(directory)
            lib_file = temp_dir / "lib.sh"
            initd_stub = temp_dir / "initd"
            lib_file.write_text(
                failclosed_src.replace("/etc/init.d/openclash", str(initd_stub))
            )
            res_status = subprocess.run(
                [
                    "sh",
                    "-c",
                    '. "$1"; '
                    'printf "#!/bin/sh\\necho not running\\n" > "$2"; chmod +x "$2"; '
                    'if openclash_running; then echo YES1; else echo NO1; fi; '
                    'printf "#!/bin/sh\\necho running\\n" > "$2"; '
                    'if openclash_running; then echo YES2; else echo NO2; fi',
                    "test",
                    str(lib_file),
                    str(initd_stub),
                ],
                text=True,
                capture_output=True,
                env=os.environ,
            )
            self.assertEqual(res_status.returncode, 0, res_status.stderr)
            self.assertEqual(res_status.stdout.splitlines(), ["NO1", "YES2"])

        bad_failclosed = subprocess.run(
            ["sh", "-s", "--"],
            input=failclosed_src + '\nvalidate_inputs\n',
            text=True,
            capture_output=True,
            env={**os.environ, "NFT_TABLE_NAME": "fw4; flush ruleset"},
        )
        self.assertNotEqual(bad_failclosed.returncode, 0)

        installer = ROOT / "setup/openclash/install.sh"
        for bad_url in (
            "http://example.invalid/base",
            "https://user:pass@example.invalid/base",
            "https://example.invalid/../escape",
        ):
            with self.subTest(base_url=bad_url):
                res_inst = subprocess.run(
                    ["sh", str(installer), "--base-url", bad_url],
                    text=True,
                    capture_output=True,
                )
                self.assertNotEqual(res_inst.returncode, 0)

        cron_script = ROOT / "setup/openclash/scripts/setup_adblock_cron.sh"
        res_cron_no_sha = subprocess.run(
            ["sh", str(cron_script)],
            text=True,
            capture_output=True,
            env={k: v for k, v in os.environ.items() if k not in {"EXPECTED_SCRIPT_SHA256", "LOCAL_SCRIPT_PATH"}},
        )
        self.assertNotEqual(res_cron_no_sha.returncode, 0)
        res_cron_bad_sched = subprocess.run(
            ["sh", str(cron_script)],
            text=True,
            capture_output=True,
            env={**os.environ, "CRON_SCHEDULE": "0 * * * *; touch /tmp/pwn", "LOCAL_SCRIPT_PATH": str(ADBLOCK)},
        )
        self.assertNotEqual(res_cron_bad_sched.returncode, 0)


if __name__ == "__main__":
    unittest.main()
