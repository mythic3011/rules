"""
Shared helpers and constants for OpenClash Guard integration tests.

Import from here instead of duplicating values across test modules.
"""
from __future__ import annotations

import atexit
import errno
import os
import pty
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Any, Mapping

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT / "internal" / "python") not in sys.path:
    sys.path.insert(0, str(ROOT / "internal" / "python"))

from ai_profiles.distribution import load_distribution  # noqa: E402
from ai_profiles.settings import AI_DISTRIBUTION_PATH  # noqa: E402
from internal.python.generate_openclash_guard_runtime import (  # noqa: E402
    TEMPLATES_OUTPUT_PATH,
)

DISTRIBUTION = load_distribution(AI_DISTRIBUTION_PATH)

BUNDLE = ROOT / DISTRIBUTION.artifact("guard-bundle").path
FIXTURE_DIR = ROOT / "tests" / "fixtures" / "synthetic" / "openclash-guard"
POLICY = FIXTURE_DIR / "policy.json"
POLICY_GEO = FIXTURE_DIR / "policy-geo.json"
TEMPLATES_FILE = Path(TEMPLATES_OUTPUT_PATH)


def kill_process_group(
    pid: int,
    *,
    grace_seconds: float = 0.25,
    wait_seconds: float = 2.0,
) -> None:
    """Stop a process group created exclusively for one test invocation."""
    try:
        os.killpg(pid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        return

    grace_deadline = time.monotonic() + max(0.0, grace_seconds)
    while time.monotonic() < grace_deadline:
        try:
            os.killpg(pid, 0)
        except (ProcessLookupError, PermissionError):
            return
        time.sleep(0.02)

    try:
        os.killpg(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        return

    wait_deadline = time.monotonic() + max(0.0, wait_seconds)
    while time.monotonic() < wait_deadline:
        try:
            os.killpg(pid, 0)
        except (ProcessLookupError, PermissionError):
            return
        time.sleep(0.02)


def run_guard_process(
    command: list[str],
    *,
    env: Mapping[str, str],
    cwd: str | Path,
    timeout: float,
    input: str | None = None,
) -> subprocess.CompletedProcess[str]:
    """Preserve the CLI timeout while ensuring descendants cannot outlive it."""
    with subprocess.Popen(
        command, env=env, cwd=cwd, text=True,
        stdin=subprocess.PIPE if input is not None else subprocess.DEVNULL,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True,
    ) as process:
        try:
            stdout, stderr = process.communicate(input, timeout=timeout)
        except BaseException:
            # subprocess.run only kills its immediate child on timeout. Shell
            # grandchildren can otherwise keep writing to a fixture during teardown.
            kill_process_group(process.pid)
            try:
                process.communicate(timeout=2.0)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=1.0)
            raise
        return subprocess.CompletedProcess(command, process.returncode, stdout, stderr)


def _drain_pty_fd(fd: int, chunks: bytearray) -> None:
    """Read any currently buffered bytes from non-blocking PTY master fd."""
    while True:
        try:
            chunk = os.read(fd, 65536)
        except BlockingIOError:
            break
        except OSError as exc:
            if exc.errno in (errno.EAGAIN, errno.EWOULDBLOCK, errno.EIO):
                break
            raise
        if not chunk:
            break
        chunks.extend(chunk)


def run_guard_tty(
    *,
    bundle: Path = BUNDLE,
    input_text: str,
    args: tuple[str, ...] = (),
    env: Mapping[str, str],
    cwd: str | Path,
    timeout: float = 12.0,
    script_stdin: bool = False,
    prompt_marker: bytes = b"Select an action",
) -> subprocess.CompletedProcess[str]:
    """Run a shell script under a PTY, feeding script_stdin asynchronously if needed."""
    payload_bytes = bundle.read_bytes() if script_stdin else b""
    source_read = source_write = -1
    if script_stdin:
        source_read, source_write = os.pipe()
    command = ["/bin/sh", "-s", "--", *args] if script_stdin else ["/bin/sh", str(bundle), *args]
    try:
        pid, master = pty.fork()
    except BaseException:
        if source_read != -1:
            os.close(source_read)
        if source_write != -1:
            os.close(source_write)
        raise

    if pid == 0:
        try:
            if script_stdin:
                os.close(source_write)
                os.dup2(source_read, 0)
                os.close(source_read)
            os.chdir(cwd)
            os.execve("/bin/sh", command, dict(env))
        except BaseException:
            os._exit(127)

    chunks = bytearray()
    exited = False
    writer_thread: threading.Thread | None = None
    try:
        os.set_blocking(master, False)
        if script_stdin:
            os.close(source_read)
            source_read = -1

            def _feed_script() -> None:
                try:
                    view = memoryview(payload_bytes)
                    sent = 0
                    while sent < len(view):
                        sent += os.write(source_write, view[sent:])
                except (BrokenPipeError, OSError):
                    pass
                finally:
                    try:
                        os.close(source_write)
                    except OSError:
                        pass

            writer_thread = threading.Thread(target=_feed_script, daemon=True)
            writer_thread.start()

        deadline = time.monotonic() + timeout
        input_sent = False
        while time.monotonic() < deadline:
            remaining = max(0.0, deadline - time.monotonic())
            ready, _, _ = select.select([master], [], [], min(0.05, remaining))
            if ready:
                _drain_pty_fd(master, chunks)
            if not input_sent and prompt_marker in chunks:
                if input_text:
                    os.write(master, input_text.encode("utf-8"))
                input_sent = True
            waited, status = os.waitpid(pid, os.WNOHANG)
            if waited == pid:
                exited = True
                _drain_pty_fd(master, chunks)
                return subprocess.CompletedProcess(
                    args=command,
                    returncode=os.waitstatus_to_exitcode(status),
                    stdout=bytes(chunks).decode("utf-8", errors="replace"),
                    stderr="",
                )
            if ready and not chunks:
                time.sleep(0.01)

        raise subprocess.TimeoutExpired(
            command,
            timeout,
            output=bytes(chunks).decode("utf-8", errors="replace"),
        )
    finally:
        if not exited:
            kill_process_group(pid)
            try:
                os.waitpid(pid, 0)
            except ChildProcessError:
                pass
        try:
            os.close(master)
        except OSError:
            pass
        if source_read != -1:
            try:
                os.close(source_read)
            except OSError:
                pass
        if writer_thread is not None:
            writer_thread.join(timeout=1.0)
        elif source_write != -1:
            try:
                os.close(source_write)
            except OSError:
                pass

# ── Distribution URL helpers ────────────────────────────────────────────────

def distribution_url(source_id: str, path: str) -> str:
    """Return the full fetch URL for *path* on *source_id* channel."""
    source = DISTRIBUTION.channel_by_type(source_id)
    base = source.base_url.format(
        repository=DISTRIBUTION.repository,
        version=DISTRIBUTION.default_ref,
    )
    return f"{base}/{path}"


def artifact_path(role: str) -> str:
    return DISTRIBUTION.artifact(role).path


def policy_url(source_id: str = "github-raw") -> str:
    return distribution_url(source_id, artifact_path("runtime-policy"))


def templates_url(source_id: str = "github-raw") -> str:
    """URL for the companion template catalog on *source_id*."""
    # Templates are a sibling of the runtime policy in the same distribution tree.
    templates_rel = "cfg/runtime/openclash-guard-templates.json"
    return distribution_url(source_id, templates_rel)


def policy_and_templates_fetch_map(
    source_id: str = "github-raw",
    policy_body: str | None = None,
    templates_body: str | None = None,
) -> dict[str, dict[str, str]]:
    """
    Return a fetch-map dict that satisfies the policy+templates pair check that
    preflight performs before any Setup action.
    """
    if policy_body is None:
        policy_body = POLICY.read_text(encoding="utf-8")
    if templates_body is None:
        templates_body = TEMPLATES_FILE.read_text(encoding="utf-8")
    return {
        policy_url(source_id): {"body": policy_body},
        templates_url(source_id): {"body": templates_body},
    }


# ── Menu action numbers ─────────────────────────────────────────────────────
# These mirror the choices printed by guard_menu() in menu.sh.
# Two separate menus exist: one for uninitialized state, one for valid state.

class MenuUninitialized:
    """Choices shown when guard runtime is not yet provisioned."""
    SETUP = "1"
    STATUS = "2"
    DOCTOR = "3"
    EXIT = "0"


class MenuReady:
    """Choices shown when guard runtime is fully provisioned and valid."""
    REFRESH = "1"
    APPLY = "2"
    STATUS = "3"
    DOCTOR = "4"
    REMOVE = "5"
    EXIT = "0"


# ── Menu text anchors ───────────────────────────────────────────────────────

MENU_HEADER = "OpenClash Guard"
MENU_PROMPT = "Select an action"
MENU_SETUP_LABEL = "Setup"           # label shown in uninitialized menu
MENU_APPLY_LABEL = "Apply / reconcile"
MENU_REFRESH_LABEL = "Refresh runtime assets"
MENU_REMOVE_LABEL = "Remove firewall rules"

# ── CLI output anchors ──────────────────────────────────────────────────────

MSG_SETUP_COMPLETE = "setup complete"
MSG_RECONCILED = "reconciled table"
MSG_REFRESH_KEPT = "keeping the installed runtime pair"  # on refresh failure

# ── JSON environment field sets ─────────────────────────────────────────────
# Exact key sets that guard_env_json() emits for each top-level object.

OPENCLASH_JSON_KEYS = {"installed", "enabled", "running", "healthy"}
DNS_JSON_KEYS = {
    "backend",
    "dnsmasqEnabled",
    "dnsmasqRunning",
    "adguardhomeEnabled",
    "adguardhomeRunning",
    "domainSetBackend",
}
NETWORK_JSON_KEYS = {"ipv6", "directRegion", "directRegionReason"}
PROXY_JSON_KEYS = {"healthy", "region", "regionReason", "route"}


def assert_env_json_shape(test_case: Any, payload: dict[str, Any]) -> None:
    """Assert that every top-level env-json object has the correct key set."""
    test_case.assertEqual(set(payload["openclash"]), OPENCLASH_JSON_KEYS)
    test_case.assertEqual(set(payload["dns"]), DNS_JSON_KEYS)
    test_case.assertEqual(set(payload["network"]), NETWORK_JSON_KEYS)
    test_case.assertEqual(set(payload["proxy"]), PROXY_JSON_KEYS)


_SHARED_FAKE_BIN_CACHE: dict[tuple[tuple[str, str], ...], Path] = {}


def shared_fake_bin_dir(tools: Mapping[str, str]) -> Path:
    """Return a cached process-wide directory containing fake test binaries."""
    key = tuple(sorted((name, body) for name, body in tools.items()))
    cached = _SHARED_FAKE_BIN_CACHE.get(key)
    if cached is not None and cached.is_dir():
        return cached
    directory = Path(tempfile.mkdtemp(prefix="ocg-fakebin-"))
    atexit.register(shutil.rmtree, str(directory), ignore_errors=True)
    py_shebang = f"#!{sys.executable} -IS\n"
    for name, body in key:
        if body.startswith("#!/usr/bin/env python3\n"):
            body = py_shebang + body.removeprefix("#!/usr/bin/env python3\n")
        path = directory / name
        path.write_text(body, encoding="utf-8")
        path.chmod(0o755)
    _SHARED_FAKE_BIN_CACHE[key] = directory
    return directory


def install_fake_service(
    initd_dir: Path,
    svc_state: Path,
    name: str,
    fake_initd_path: Path,
    *,
    enabled: bool = False,
    running: bool = False,
) -> None:
    target = initd_dir / name
    if not target.exists():
        try:
            target.symlink_to(fake_initd_path)
        except OSError:
            shutil.copy2(fake_initd_path, target)
    if enabled:
        (svc_state / f"{name}.enabled").write_text("", encoding="utf-8")
    if running:
        (svc_state / f"{name}.running").write_text("", encoding="utf-8")
