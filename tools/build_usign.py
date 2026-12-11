#!/usr/bin/env python3
"""Build a pinned, hash-checked upstream usign in an explicit disposable directory."""
from __future__ import annotations

import argparse
import hashlib
import io
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
_PY_ROOT = ROOT / "internal" / "python"
if str(_PY_ROOT) not in sys.path:
    sys.path.insert(0, str(_PY_ROOT))

from ai_profiles.io_utils import fetch_https_bytes

REVISION = "c4c72b1b07945ee192361dc751291a7c98d6adcd"
ARCHIVE_SHA256 = "d647f4978f56a159fe29c6888fadb1c008d0be52168c3215338f14bc47a3ae25"
MAX_ARCHIVE_BYTES = 20 * 1024 * 1024


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, required=True)
    args = parser.parse_args()
    root = args.directory.resolve()
    root.mkdir(parents=True, exist_ok=False)
    try:
        data, _, _ = fetch_https_bytes(
            f"https://codeload.github.com/openwrt/usign/tar.gz/{REVISION}",
            timeout=60.0,
            max_bytes=MAX_ARCHIVE_BYTES,
            user_agent="mythic3011-rules-build-usign/1",
        )
        if hashlib.sha256(data).hexdigest() != ARCHIVE_SHA256:
            raise RuntimeError("usign source archive hash mismatch")
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
            archive.extractall(root, filter="data")
        subprocess.run(
            ["cmake", "-S", str(root / f"usign-{REVISION}"), "-B", str(root / "build"), "-DUSE_LIBUBOX=OFF"],
            check=True,
            timeout=300,
        )
        subprocess.run(["cmake", "--build", str(root / "build")], check=True, timeout=300)
    except Exception:
        shutil.rmtree(root, ignore_errors=True)
        raise


if __name__ == "__main__":
    main()
