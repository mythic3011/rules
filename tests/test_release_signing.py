from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
USIGN = os.environ.get("USIGN_BIN") or shutil.which("usign")


@unittest.skipUnless(USIGN, "set USIGN_BIN to run real usign release-verification tests")
class ReleaseSigningTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.bin = self.base / "bin"
        self.bin.mkdir()
        (self.bin / "usign").symlink_to(Path(USIGN).resolve())
        self.env = dict(os.environ, PATH=str(self.bin) + os.pathsep + os.environ["PATH"])
        self.env["RELEASE_FIXTURES"] = str(self.base)
        for name in ("trusted", "attacker"):
            subprocess.run([USIGN, "-G", "-s", str(self.base / (name + ".sec")),
                            "-p", str(self.base / (name + ".pub"))], check=True)
        config = json.loads((ROOT / "internal/config/release-signing.json").read_text())
        self.key = (self.base / "trusted.pub").read_text().rstrip()
        self.installer = self.base / "install.sh"
        self.installer.write_text((ROOT / "setup/openclash/install.sh").read_text().replace(config["publicKey"].rstrip(), self.key))
        self.library = self.base / "distribution.sh"
        self.library.write_text((ROOT / "shell/lib/distribution.sh").read_text().replace(config["publicKey"].rstrip(), self.key))
        self.bundle = self.base / "openclash-guard.sh"
        self.bundle.write_text('#!/bin/sh\n# GENERATED FILE\nmain() { :; }\nmain "$@"\n')
        self.transport = self.bin / "curl"
        self.transport.write_text("""#!/bin/sh
set -eu
dest=
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) dest=$2; shift 2;;
    --retry|--proto|--proto-redir|--max-redirs|--max-filesize|--connect-timeout|--max-time) shift 2;;
    --) shift; url=$1; break;;
    -*) shift;;
    *) url=$1; shift;;
  esac
done
cp "$RELEASE_FIXTURES/$(basename "$url")" "$dest"
""")
        self.transport.chmod(0o755)
        self.target = self.base / "installed"

    def publish(self, case: str) -> None:
        self.bundle.write_text('#!/bin/sh\n# GENERATED FILE\nmain() { :; }\nmain "$@"\n')
        sig = self.base / "openclash-guard.sh.sig"
        sig.unlink(missing_ok=True)
        key = "attacker" if case == "wrong-key" else "trusted"
        subprocess.run([USIGN, "-S", "-m", str(self.bundle), "-s", str(self.base / (key + ".sec")), "-x", str(sig)], check=True)
        if case == "tampered":
            with self.bundle.open("a") as handle:
                handle.write("# attacker changed executable bytes\n")
        if case == "missing":
            sig.unlink()
        if case == "malformed":
            sig.write_text("not a signature\n")
        # The attacker controls all unsigned same-source checksums and metadata.
        digest = hashlib.sha256(self.bundle.read_bytes()).hexdigest()
        (self.base / "openclash-guard.sha256").write_text(digest + "  openclash-guard.sh\n")
        (self.base / "manifest.json").write_text(json.dumps({"sha256": digest}))
        self.target.write_text("preserve installed bundle\n")

    def run_boundary(self, boundary: str) -> subprocess.CompletedProcess[str]:
        if boundary == "installer":
            command = ["/bin/sh", str(self.installer), "--base-url", "https://fixtures.invalid", "--output", str(self.target)]
        else:
            script = r'''
set -eu
file_mktemp() { mktemp "$RELEASE_FIXTURES/temp.XXXXXX"; }
file_sha256() { shasum -a 256 "$1" | awk '{print $1}'; }
file_atomic_replace() { cp "$2" "$1"; }
fetch_http() { cp "$RELEASE_FIXTURES/$(basename "$1")" "$2"; }
log_error() { printf '%s\n' "$*" >&2; }
. "$1"
guard_distribution_fetch_bundle "$2" auto
'''
            command = ["/bin/sh", "-c", script, "test", str(self.library), str(self.target)]
        return subprocess.run(command, env=self.env, text=True, capture_output=True, timeout=20)

    def test_download_boundaries_verify_signatures_before_replacing(self) -> None:
        for boundary in ("installer", "updater"):
            for case in ("valid", "tampered", "wrong-key", "missing", "malformed"):
                with self.subTest(boundary=boundary, case=case):
                    self.publish(case)
                    result = self.run_boundary(boundary)
                    if case == "valid":
                        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                        self.assertEqual(self.target.read_bytes(), self.bundle.read_bytes())
                        self.assertTrue(self.target.stat().st_mode & 0o111)
                    else:
                        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                        self.assertEqual(self.target.read_text(), "preserve installed bundle\n")
                    self.assertFalse(list(self.base.glob(".guard-download.*")))
                    self.assertFalse(list(self.base.glob("temp.*")))

    def test_failing_verifier_fails_closed(self) -> None:
        (self.bin / "usign").unlink()
        # A present verifier that cannot execute must fail closed as well.
        (self.bin / "usign").write_text("#!/bin/sh\nexit 127\n")
        (self.bin / "usign").chmod(0o755)
        for boundary in ("installer", "updater"):
            with self.subTest(boundary=boundary):
                self.publish("valid")
                self.assertNotEqual(self.run_boundary(boundary).returncode, 0)
                self.assertEqual(self.target.read_text(), "preserve installed bundle\n")


if __name__ == "__main__":
    unittest.main()
