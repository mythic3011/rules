#!/usr/bin/env python3
"""Verify the published Guard bundle with the repository's public release key."""
from __future__ import annotations

import argparse
import hashlib
import json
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
    parser.add_argument("--usign", default="usign")
    args = parser.parse_args()
    config = load_release_signing_config(ROOT / "internal/config/release-signing.json")
    catalog = json.loads(
        (ROOT / "internal/config/ai-routing/catalogs/distribution.json").read_text(encoding="utf-8")
    )
    artifacts = {a["role"]: ROOT / a["path"] for a in catalog["artifacts"]}
    bundle = artifacts["guard-bundle"]
    digest = hashlib.sha256(bundle.read_bytes()).hexdigest()
    manifest_path = artifacts.get("guard-manifest")
    if manifest_path and manifest_path.is_file():
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        if manifest.get("sha256") != digest:
            raise RuntimeError("bundle sha256 does not match dist/manifest.json")
    checksum_path = artifacts.get("guard-checksum")
    if checksum_path and checksum_path.is_file():
        expected_line = f"{digest}  {bundle.name}\n"
        if checksum_path.read_text(encoding="utf-8") != expected_line:
            raise RuntimeError("bundle sha256 does not match dist/openclash-guard.sha256")
    with tempfile.TemporaryDirectory(prefix="guard-verify-") as tmp:
        key = Path(tmp) / "release.pub"
        key.write_text(config["publicKey"], encoding="utf-8")
        subprocess.run(
            [
                args.usign,
                "-V",
                "-q",
                "-m",
                str(bundle),
                "-p",
                str(key),
                "-x",
                str(artifacts["guard-signature"]),
            ],
            check=True,
            timeout=60,
        )


if __name__ == "__main__":
    main()
