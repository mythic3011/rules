from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

from guard_test_helpers import run_guard_process, run_guard_tty


class GuardProcessHelperTests(unittest.TestCase):
    def test_preserves_input_streams_and_exit_status(self):
        with tempfile.TemporaryDirectory() as directory:
            result = run_guard_process(
                [sys.executable, "-c", "import sys; print(sys.stdin.read()); print('diagnostic', file=sys.stderr); sys.exit(7)"],
                input="control", env=os.environ, cwd=directory, timeout=5,
            )
        self.assertEqual(result.returncode, 7)
        self.assertEqual(result.stdout, "control\n")
        self.assertEqual(result.stderr, "diagnostic\n")

    @unittest.skipUnless(hasattr(os, "fork"), "Guard integration tests require POSIX process groups")
    def test_timeout_prevents_descendant_writes_after_teardown(self):
        script = """
import os, pathlib, sys, time
ready, release, marker = map(pathlib.Path, sys.argv[1:])
if os.fork() == 0:
    for fd in (0, 1, 2):
        os.close(fd)
    ready.write_text('ready')
    while not release.exists():
        time.sleep(0.01)
    marker.write_text('escaped')
    os._exit(0)
time.sleep(30)
"""
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            ready, release, marker = (base / name for name in ("ready", "release", "marker"))
            try:
                with self.assertRaises(subprocess.TimeoutExpired):
                    run_guard_process(
                        [sys.executable, "-c", script, str(ready), str(release), str(marker)],
                        env=os.environ, cwd=directory, timeout=1,
                    )
                self.assertTrue(ready.exists(), "descendant must start before the timeout")
            finally:
                release.touch()
            deadline = time.monotonic() + 0.5
            while time.monotonic() < deadline and not marker.exists():
                time.sleep(0.01)
            self.assertFalse(marker.exists(), "timed-out test left a child that wrote after cleanup")

    def test_run_guard_tty_handles_large_script_stdin_without_deadlock(self):
        with tempfile.TemporaryDirectory() as directory:
            bundle = Path(directory) / "large.sh"
            padding = "# " + ("x" * 78) + "\n"
            script = (padding * 2400) + (
                "printf 'Select an action: '\n"
                "IFS= read -r choice </dev/tty\n"
                "printf 'CHOICE=%s\\n' \"$choice\"\n"
            )
            self.assertGreater(len(script.encode("utf-8")), 131072)
            bundle.write_text(script, encoding="utf-8")
            result = run_guard_tty(
                bundle=bundle,
                input_text="0\n",
                env=os.environ,
                cwd=directory,
                timeout=8.0,
                script_stdin=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("CHOICE=0", result.stdout)

    @unittest.skipUnless(hasattr(os, "fork"), "Guard integration tests require POSIX process groups")
    def test_run_guard_tty_timeout_cleans_up_descendant_group(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            ready, release, marker = (base / name for name in ("ready", "release", "marker"))
            bundle = base / "hang.sh"
            bundle.write_text(
                f"""#!/bin/sh
python3 -c '
import os, pathlib, sys, time
ready, release, marker = map(pathlib.Path, sys.argv[1:])
if os.fork() == 0:
    ready.write_text("ready")
    while not release.exists():
        time.sleep(0.01)
    marker.write_text("escaped")
    os._exit(0)
time.sleep(30)
' '{ready}' '{release}' '{marker}'
""",
                encoding="utf-8",
            )
            try:
                with self.assertRaises(subprocess.TimeoutExpired):
                    run_guard_tty(
                        bundle=bundle,
                        input_text="",
                        env=os.environ,
                        cwd=directory,
                        timeout=0.8,
                        script_stdin=False,
                        prompt_marker=b"__NEVER__",
                    )
                self.assertTrue(ready.exists(), "descendant must start before PTY timeout")
            finally:
                release.touch()
            deadline = time.monotonic() + 0.5
            while time.monotonic() < deadline and not marker.exists():
                time.sleep(0.01)
            self.assertFalse(marker.exists(), "timed-out PTY test left a descendant that wrote after cleanup")
