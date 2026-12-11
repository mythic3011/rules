"""Shared Layer-0 I/O, atomic file replacement, YAML, and HTTPS fetch helpers."""
from __future__ import annotations

import base64
import os
import tempfile
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit


DEFAULT_MAX_FETCH_BYTES = 16 * 1024 * 1024
DEFAULT_MAX_REDIRECTS = 8


def atomic_write_bytes(
    path: Path | str,
    data: bytes,
    *,
    mode: int = 0o644,
    skip_if_unchanged: bool = True,
    fsync_dir: bool = False,
) -> bool:
    """Atomically write bytes via a sibling temp file with fchmod, fsync, and os.replace."""
    destination = Path(path)
    if destination.exists() and destination.is_dir():
        raise IsADirectoryError(f"destination is a directory: {destination}")

    if skip_if_unchanged and destination.is_file():
        try:
            existing = destination.read_bytes()
            current_mode = os.stat(destination).st_mode & 0o777
            if existing == data and current_mode == mode:
                return False
        except OSError:
            pass

    destination.parent.mkdir(parents=True, exist_ok=True)
    fd: int | None = None
    tmp_path: Path | None = None
    try:
        fd, tmp_name = tempfile.mkstemp(
            prefix=f".{destination.name}.",
            suffix=".tmp",
            dir=str(destination.parent),
        )
        tmp_path = Path(tmp_name)
        os.fchmod(fd, mode)
        with os.fdopen(fd, "wb") as stream:
            fd = None
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(tmp_path, destination)
        tmp_path = None
        if fsync_dir:
            try:
                dir_fd = os.open(destination.parent, os.O_RDONLY)
            except OSError:
                dir_fd = None
            if dir_fd is not None:
                try:
                    os.fsync(dir_fd)
                finally:
                    os.close(dir_fd)
        return True
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass
        if tmp_path is not None:
            try:
                tmp_path.unlink()
            except OSError:
                pass


def atomic_write_text(
    path: Path | str,
    content: str,
    *,
    mode: int = 0o644,
    encoding: str = "utf-8",
    skip_if_unchanged: bool = True,
    fsync_dir: bool = False,
) -> bool:
    """Atomically write UTF-8 text preserving LF line endings."""
    return atomic_write_bytes(
        path,
        content.encode(encoding),
        mode=mode,
        skip_if_unchanged=skip_if_unchanged,
        fsync_dir=fsync_dir,
    )


def make_unique_yaml_loader(error_cls: type[Exception] = ValueError) -> type[Any]:
    """Return a PyYAML SafeLoader subclass rejecting duplicate or unhashable mapping keys."""
    import yaml

    base_loader = getattr(yaml, "CSafeLoader", yaml.SafeLoader)

    class _UniqueKeyLoader(base_loader):
        pass

    def _construct_unique_mapping(
        loader: _UniqueKeyLoader,
        node: yaml.MappingNode,
        deep: bool = False,
    ) -> dict[object, object]:
        result: dict[object, object] = {}
        for key_node, value_node in node.value:
            key = loader.construct_object(key_node, deep=deep)
            try:
                duplicate = key in result
            except TypeError as exc:
                raise error_cls("YAML mapping keys must be scalar values") from exc
            if duplicate:
                mark = getattr(key_node, "start_mark", None)
                location = f" at line {mark.line + 1}" if mark is not None else ""
                raise error_cls(f"duplicate mapping key {key!r}{location}")
            result[key] = loader.construct_object(value_node, deep=deep)
        return result

    _UniqueKeyLoader.add_constructor(
        yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG,
        _construct_unique_mapping,
    )
    return _UniqueKeyLoader


def load_yaml_unique(
    text: str,
    *,
    loader_cls: type[Any] | None = None,
    error_cls: type[Exception] = ValueError,
) -> object:
    """Parse a single YAML document rejecting duplicate or unhashable keys."""
    cls = loader_cls or make_unique_yaml_loader(error_cls)
    loader = cls(text)
    try:
        return loader.get_single_data()
    finally:
        loader.dispose()


def load_release_signing_config(path: Path) -> dict[str, Any]:
    """Load and validate internal/config/release-signing.json."""
    import json

    raw = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(raw, dict):
        raise ValueError("release-signing config must be a JSON object")
    version = raw.get("schemaVersion")
    if type(version) is not int or version != 1 or raw.get("format") != "usign":
        raise ValueError("Unsupported release-signing contract")
    key = raw.get("publicKey")
    if not isinstance(key, str):
        raise ValueError("Invalid usign public key")
    lines = key.splitlines()
    if len(lines) != 2 or not lines[0].startswith("untrusted comment: "):
        raise ValueError("Invalid usign public key envelope")
    try:
        decoded = base64.b64decode(lines[1], validate=True)
    except Exception as exc:
        raise ValueError("Invalid usign public key encoding") from exc
    if len(decoded) != 42:
        raise ValueError("Invalid usign public key")
    if "'" in key:
        raise ValueError("Invalid signing projection")
    return raw


class _HttpsRedirectHandler(urllib.request.HTTPRedirectHandler):
    def __init__(
        self,
        initial_url: str,
        *,
        max_redirects: int = DEFAULT_MAX_REDIRECTS,
        allowed_hosts: frozenset[str] | None = None,
    ) -> None:
        super().__init__()
        self.seen = {initial_url}
        self.redirects: list[str] = []
        self.max_redirects = max_redirects
        self.allowed_hosts = allowed_hosts

    def redirect_request(
        self,
        request: urllib.request.Request,
        file_pointer: object,
        code: int,
        message: str,
        headers: object,
        new_url: str,
    ) -> urllib.request.Request | None:
        parsed = urlsplit(new_url)
        if parsed.scheme != "https" or not parsed.netloc:
            raise urllib.error.HTTPError(
                new_url, code, "non-HTTPS redirect rejected", headers, None
            )
        if self.allowed_hosts is not None and (parsed.hostname or "").lower() not in self.allowed_hosts:
            raise urllib.error.HTTPError(
                new_url, code, "redirect target host not allowed", headers, None
            )
        if new_url in self.seen:
            raise urllib.error.HTTPError(new_url, code, "redirect loop", headers, None)
        if len(self.redirects) >= self.max_redirects:
            raise urllib.error.HTTPError(new_url, code, "too many redirects", headers, None)
        self.seen.add(new_url)
        self.redirects.append(new_url)
        return super().redirect_request(
            request, file_pointer, code, message, headers, new_url
        )


def fetch_https_bytes(
    url: str,
    *,
    timeout: float = 30.0,
    max_bytes: int = DEFAULT_MAX_FETCH_BYTES,
    user_agent: str = "mythic3011-rules/1",
    accept: str | None = None,
    max_redirects: int = DEFAULT_MAX_REDIRECTS,
    allowed_redirect_hosts: frozenset[str] | None = None,
) -> tuple[bytes, str, int]:
    """Fetch an HTTPS URL using an opener without file/ftp/http handlers and bounded size."""
    parsed = urlsplit(url)
    if parsed.scheme != "https" or not parsed.netloc:
        raise ValueError(f"HTTPS URL required: {url}")
    if timeout <= 0:
        raise ValueError(f"timeout must be positive: {timeout}")
    if max_bytes <= 0:
        raise ValueError(f"max_bytes must be positive: {max_bytes}")

    tracker = _HttpsRedirectHandler(
        url,
        max_redirects=max_redirects,
        allowed_hosts=allowed_redirect_hosts,
    )
    # Build opener directly from HTTPSHandler + redirect handler so FileHandler/HTTPHandler/FTPHandler are disabled.
    opener = urllib.request.OpenerDirector()
    for handler in (
        urllib.request.HTTPSHandler(),
        tracker,
        urllib.request.HTTPDefaultErrorHandler(),
        urllib.request.HTTPErrorProcessor(),
    ):
        opener.add_handler(handler)

    headers = {"User-Agent": user_agent}
    if accept:
        headers["Accept"] = accept
    request = urllib.request.Request(url, headers=headers)
    with opener.open(request, timeout=timeout) as response:
        status = getattr(response, "status", 200)
        if status != 200:
            raise RuntimeError(f"unexpected HTTP status {status} for {url}")
        final_url = response.geturl()
        final_parsed = urlsplit(final_url)
        if final_parsed.scheme != "https" or not final_parsed.netloc:
            raise RuntimeError(f"final response URL must be HTTPS: {final_url}")
        body = response.read(max_bytes + 1)
    if len(body) > max_bytes:
        raise RuntimeError(f"response from {url} exceeds {max_bytes} byte limit")
    return body, final_url, len(tracker.redirects)


def safe_resolve_under(root: Path, rel_path: object) -> Path:
    """Resolve a repository-relative path and reject directory traversal outside root."""
    if not isinstance(rel_path, str) or not rel_path.strip():
        raise ValueError(f"invalid relative path: {rel_path!r}")
    root_resolved = root.resolve()
    candidate = (root_resolved / rel_path).resolve()
    if not candidate.is_relative_to(root_resolved):
        raise ValueError(f"path escapes repository root {root_resolved}: {rel_path}")
    return candidate
