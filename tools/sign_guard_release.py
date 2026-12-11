#!/usr/bin/env python3
"""Sign a reviewed Guard bundle using an externally held usign private key."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
_PY_ROOT = ROOT / "internal" / "python"
if str(_PY_ROOT) not in sys.path:
    sys.path.insert(0, str(_PY_ROOT))

from ai_profiles.io_utils import load_release_signing_config


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--key", type=Path, required=True)
    parser.add_argument("--usign", default="usign")
    args = parser.parse_args()
    key = args.key.resolve(strict=True)
    if not key.is_file():
        parser.error("private signing key must be a regular file")
    if key.is_relative_to(ROOT):
        parser.error("private signing keys must remain outside the repository")
    key_stat = key.stat()
    if key_stat.st_uid != os.getuid():
        parser.error("private signing key must be owned by the current user")
    if key_stat.st_mode & 0o077:
        parser.error("private signing key must not be accessible to group or others")
    config = load_release_signing_config(ROOT / "internal/config/release-signing.json")
    distribution = json.loads(
        (ROOT / "internal/config/ai-routing/catalogs/distribution.json").read_text(encoding="utf-8")
    )
    artifacts = {a["role"]: ROOT / a["path"] for a in distribution["artifacts"]}
    bundle = artifacts["guard-bundle"]
    signature = artifacts["guard-signature"]
    bundle_bytes = bundle.read_bytes()
    digest = hashlib.sha256(bundle_bytes).hexdigest()
    manifest_path = artifacts.get("guard-manifest")
    if manifest_path and manifest_path.is_file():
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        if manifest.get("sha256") != digest:
            raise RuntimeError("bundle sha256 does not match dist/manifest.json; rebuild first")
    checksum_path = artifacts.get("guard-checksum")
    if checksum_path and checksum_path.is_file():
        expected_line = f"{digest}  {bundle.name}\n"
        if checksum_path.read_text(encoding="utf-8") != expected_line:
            raise RuntimeError("bundle sha256 does not match dist/openclash-guard.sha256; rebuild first")

    subprocess.run(["/bin/sh", "-n", str(bundle)], check=True, timeout=30)
    # Sign an immutable snapshot and verify before publishing the detached signature.
    with tempfile.TemporaryDirectory(prefix=".guard-sign-", dir=signature.parent) as tmp:
        work = Path(tmp)
        message = work / "bundle"
        message.write_bytes(bundle_bytes)
        public = work / "release.pub"
        public.write_text(config["publicKey"], encoding="utf-8")
        pending = work / "bundle.sig"
        subprocess.run(
            [args.usign, "-S", "-m", str(message), "-s", str(key), "-x", str(pending)],
            check=True,
            timeout=60,
        )
        subprocess.run(
            [args.usign, "-V", "-q", "-m", str(message), "-p", str(public), "-x", str(pending)],
            check=True,
            timeout=60,
        )
        if bundle.read_bytes() != bundle_bytes:
            raise RuntimeError("bundle changed during signing; signature not published")
        with pending.open("rb") as handle:
            os.fsync(handle.fileno())
        os.chmod(pending, 0o644)
        os.replace(pending, signature)
    print(f"Signed {bundle.relative_to(ROOT)} -> {signature.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
