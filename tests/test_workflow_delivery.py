from __future__ import annotations

import re
import unittest

import yaml

from ai_profiles_test_support import ROOT


_PINNED_ACTION_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*@[0-9a-f]{40}$")


class WorkflowDeliveryTest(unittest.TestCase):
    def test_all_workflow_actions_are_pinned_to_commit_shas(self) -> None:
        workflows = sorted((ROOT / ".github" / "workflows").glob("*.yml"))
        self.assertTrue(workflows)
        seen = 0
        for workflow_path in workflows:
            doc = yaml.safe_load(workflow_path.read_text(encoding="utf-8"))
            for job in (doc.get("jobs") or {}).values():
                for step in job.get("steps") or []:
                    uses = step.get("uses")
                    if not uses:
                        continue
                    seen += 1
                    with self.subTest(workflow=workflow_path.name, uses=uses):
                        self.assertRegex(uses, _PINNED_ACTION_RE)
        self.assertGreaterEqual(seen, 27)

        rules_workflow = (ROOT / ".github/workflows/auto-generate-rules.yml").read_text(encoding="utf-8")
        self.assertNotIn("sudo mv", rules_workflow)
        self.assertRegex(rules_workflow, r"MIHOMO_SHA256:.*[0-9a-f]{64}")

        ai_workflow = (ROOT / ".github/workflows/auto-generate-ai-profiles.yml").read_text(encoding="utf-8")
        self.assertIn("cache: ${{ github.event_name != 'pull_request' }}", ai_workflow)

        game_cdn_workflow = yaml.safe_load(
            (ROOT / ".github/workflows/auto-update-game-cdn.yml").read_text(encoding="utf-8")
        )
        events = game_cdn_workflow.get("on", game_cdn_workflow.get(True))
        self.assertNotIn("schedule", events)

    def test_ai_workflow_watches_refactored_python_package(self) -> None:
        workflow = (ROOT / ".github/workflows/auto-generate-ai-profiles.yml").read_text(encoding="utf-8")
        self.assertGreaterEqual(workflow.count('"internal/python/ai_profiles/**"'), 2)

    def test_ai_workflow_asks_generator_for_managed_pathspecs(self) -> None:
        workflow = (ROOT / ".github/workflows/auto-generate-ai-profiles.yml").read_text(encoding="utf-8")
        self.assertGreaterEqual(workflow.count("managed-paths"), 2)
        self.assertIn('git add -A -- "${managed_paths[@]}"', workflow)
        self.assertNotIn("git add -A -- \\\n            cfg/Custom_Clash_AI.ini", workflow)

    def test_purge_workflow_follows_ai_generator_workflow_run(self) -> None:
        workflow = (ROOT / ".github/workflows/purge-jsdelivr.yml").read_text(encoding="utf-8")
        self.assertIn("- Auto generate AI profiles", workflow)
        self.assertIn("./rulesctl distribution-manifest-path", workflow)

    def test_purge_workflow_verifies_cdn_from_generated_manifest(self) -> None:
        workflow = (ROOT / ".github/workflows/purge-jsdelivr.yml").read_text(encoding="utf-8")
        self.assertIn("Verify jsDelivr published artifacts", workflow)
        self.assertIn('artifact["urls"]["cdn"]', workflow)
        self.assertIn("sha256sum", workflow)

    def test_bootstrap_alias_smoke_is_external_and_catalog_driven(self) -> None:
        workflow = (ROOT / ".github/workflows/check-bootstrap-alias.yml").read_text(
            encoding="utf-8"
        )
        checker = (ROOT / "internal/python/check_bootstrap_alias.py").read_text(
            encoding="utf-8"
        )
        self.assertIn("make check-bootstrap-alias", workflow)
        self.assertNotIn("analytics.mythic3011.com", workflow)
        self.assertIn("catalog.bootstrap_alias", checker)
        steps = yaml.safe_load(workflow)["jobs"]["smoke"]["steps"]
        setup_index = next(index for index, step in enumerate(steps) if step.get("uses", "").startswith("jdx/mise-action@"))
        install_index = next(index for index, step in enumerate(steps) if step.get("run") == "mise install")
        check_index = next(index for index, step in enumerate(steps) if step.get("run") == "make check-bootstrap-alias")
        self.assertLess(setup_index, install_index)
        self.assertLess(install_index, check_index)


if __name__ == "__main__":
    unittest.main()
