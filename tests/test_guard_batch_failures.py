from __future__ import annotations

import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "shell/apps/openclash-guard"


class GuardBatchFailureTests(unittest.TestCase):
    def test_reconcile_propagates_failures_and_never_applies_partial_render(self) -> None:
        script = r'''
set -eu
_GUARD_PREFLIGHT_COMPLETE=1
_GUARD_NFT_AVAILABLE=1
_GUARD_UCI_ENABLED=1
_GUARD_NFT_FAMILY=inet
_GUARD_NFT_TABLE=fixture
_GUARD_POLICY_STATE=ok
_GUARD_POLICY_ENFORCEMENT=reject
_guard_require_setup_for_apply() { return 0; }
_guard_cmd_needs_lock() { return 1; }
_guard_lock_release() { :; }
_guard_prepare() { return 0; }
guard_migrate_stale() { return 0; }
nft_table_exists() { return 1; }
file_mktemp() {
    [ "$FAIL_STAGE" != temp ] || return 29
    printf '%s/batch\n' "$TEST_DIR"
}
guard_kill_render() { printf '%s\n' base; [ "$FAIL_STAGE" != base ] || return 17; }
guard_game_render() { printf '%s\n' gaming; [ "$FAIL_STAGE" != gaming ] || return 18; }
guard_kill_render_final() { printf '%s\n' final; [ "$FAIL_STAGE" != final ] || return 19; }
guard_kill_apply_batch() {
    cp "$1" "$TEST_DIR/applied"
    [ "$FAIL_STAGE" != apply ] || return 23
}
cli_info() { printf '%s\n' "$*"; }
# The real dispatcher invokes reconciliation in an OR-list, so implicit
# errexit cannot enforce failure propagation inside its callees.
if _guard_dispatch reconcile; then status=0; else status=$?; fi
printf 'status=%s\n' "$status"
'''
        source = (APP / "main.sh").read_text()
        self.assertTrue(source.endswith('main "$@"\n'))
        script = source.removesuffix('main "$@"\n') + script
        for stage, expected in (("temp", 29), ("base", 17), ("gaming", 18),
                                ("final", 19), ("apply", 23), ("none", 0)):
            with self.subTest(stage=stage), tempfile.TemporaryDirectory() as directory:
                result = subprocess.run(["/bin/sh", "-c", script, "test", str(APP)],
                                        env={**os.environ, "TEST_DIR": directory, "FAIL_STAGE": stage},
                                        capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"status={expected}", result.stdout)
                self.assertFalse((Path(directory) / "batch").exists())
                applied = Path(directory) / "applied"
                self.assertEqual(applied.exists(), stage in {"apply", "none"})
                self.assertEqual("reconciled" in result.stdout, stage == "none")
                if applied.exists():
                    self.assertEqual(applied.read_text(), "base\ngaming\nfinal\n")

    def test_scope_read_failure_aborts_before_dataplane_preparation(self) -> None:
        script = r'''
set -eu
. "$1/gaming.sh"
_GUARD_POLICY_FILE=unused
guard_game_src_ips() { printf '%s\n' 10.0.0.11; }
guard_game_udp_source_ports() { printf '%s\n' 3074; }
guard_game_safe_udp_destination_ports() { printf '%s\n' 27015; }
json_list() { return 1; }
guard_game_protected_udp_ports() { printf '%s\n' 443; }
guard_dataplane_prepare() { printf '%s\n' 'unexpected preparation'; return 0; }
_guard_game_render_scoped() { printf '%s\n' 'unexpected scoped render'; }
guard_dataplane_render() { printf '%s\n' 'unexpected dataplane render'; }
if guard_game_render; then exit 10; fi
'''
        result = subprocess.run(["/bin/sh", "-c", script, "test", str(APP)],
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(result.stdout, "")

    def test_both_renderers_consume_one_destination_scope_snapshot(self) -> None:
        script = r'''
set -eu
. "$1/gaming.sh"
_GUARD_POLICY_FILE=unused
guard_game_src_ips() { printf '%s\n' 10.0.0.11; }
guard_game_udp_source_ports() { printf '%s\n' 3074; }
guard_game_safe_udp_destination_ports() { printf '%s\n' 27015; }
guard_game_protected_udp_ports() { printf '%s\n' 443; }
json_list() {
    if [ -f "$TEST_DIR/read" ]; then
        printf '%s\n' 0.0.0.0/0
    else
        : > "$TEST_DIR/read"
        printf '%s\n' 203.0.113.128/25
    fi
}
guard_dataplane_prepare() {
    _GUARD_DATAPLANE_SRCS=$1
    _GUARD_DATAPLANE_SOURCE_PORTS=$2
    _GUARD_DATAPLANE_DESTINATION_PORTS=$3
    _GUARD_DATAPLANE_DESTINATION_CIDRS=$4
}
guard_game_direct_available() { return 0; }
guard_dataplane_ready() { return 0; }
guard_dataplane_direct_iface() { printf '%s\n' wan; }
guard_dataplane_capability_mark() { printf '%s\n' 0x40000000; }
_guard_kill_add_set() { :; }
_guard_kill_add_elements() { printf 'elements %s %s\n' "$1" "$2"; }
_guard_kill_add_rule() { :; }
_GUARD_NFT_FAMILY=inet
_GUARD_NFT_TABLE=fixture
guard_dataplane_render() { printf 'dataplane %s\n' "$_GUARD_DATAPLANE_DESTINATION_CIDRS"; }
guard_game_render
'''
        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run(["/bin/sh", "-c", script, "test", str(APP)],
                                    env={**os.environ, "TEST_DIR": directory},
                                    capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("elements gaming_dst 203.0.113.128/25", result.stdout)
        self.assertIn("dataplane 203.0.113.128/25", result.stdout)
        self.assertNotIn("0.0.0.0/0", result.stdout)


if __name__ == "__main__":
    unittest.main()
